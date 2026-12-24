open Ast

(* (nazwa_zmiennej, (wartość, szerokość_bitowa)) *)
type env = (string * (int * int)) list

type res = (string * int) list

let mask_bits bits v =
  let m = 1 lsl bits in
  let r = v mod m in
  if r < 0 then r + m else r

let bits_for_limit limit =
  if limit < 0 then
    failwith (Printf.sprintf "While limit must be non-negative, got %d" limit);
  let rec go b = if (1 lsl b) > limit then b else go (b + 1) in
  max 1 (go 1)



type const_env = (string * int) list

type list_cell =
  | CConst of int
  | CReg of string * int

type list_info = {
  l_bits : int option;
  l_cells : list_cell list;
  l_min_len : int;
  l_len_reg : string option;
  l_len_bits : int;
}

type list_env = (string * list_info) list

let default_list_bits = 8

let cell_reg_name x i = Printf.sprintf "%s__%d" x i
let len_reg_name x = Printf.sprintf "%s__len" x

let get_list (lenv : list_env) (x : string) : list_info =
  match List.assoc_opt x lenv with
  | Some info -> info
  | None -> failwith ("Undefined list: " ^ x)

let set_list (lenv : list_env) (x : string) (info : list_info) : list_env =
  (x, info) :: List.remove_assoc x lenv

let list_replace_nth lst idx v =
  List.mapi (fun i x -> if i = idx then v else x) lst

let list_cell_bits (info : list_info) (bits_opt : int option) : int =
  match bits_opt with
  | Some b -> b
  | None -> (match info.l_bits with Some b -> b | None -> default_list_bits)

let check_bounds (x : string) (i : int) (info : list_info) : unit =
  let cap = List.length info.l_cells in
  if i < 0 || i >= cap then
    failwith
      (Printf.sprintf "List index out of bounds: %s[%d] (len %d)" x i cap)

let seq_of_list = function
  | [] -> None
  | x :: xs -> Some (List.fold_left (fun acc s -> Seq (acc, s)) x xs)

let rec count_appends (x : string) (s : stmt) : int =
  match s with
  | ListAppend (y, _, _, _, false) -> if y = x then 1 else 0
  | Seq (s1, s2) -> count_appends x s1 + count_appends x s2
  | If (_, _, t, e) -> max (count_appends x t) (count_appends x e)
  | While (_, _, _, lim, body) -> lim * count_appends x body
  | _ -> 0

let promote_cell (lenv : list_env) (x : string) (i : int)
    : string * int * stmt list * list_env =
  let info = get_list lenv x in
  check_bounds x i info;
  match List.nth info.l_cells i with
  | CReg (r, b) -> (r, b, [], lenv)
  | CConst v ->
      let b = list_cell_bits info None in
      let r = cell_reg_name x i in
      let info' =
        { info with l_cells = list_replace_nth info.l_cells i (CReg (r, b)) }
      in
      (r, b, [Let (r, b, Int v, false)], set_list lenv x info')

let promote_all_cells (lenv : list_env) (x : string) : stmt list * list_env =
  let info = get_list lenv x in
  let n = List.length info.l_cells in
  let rec go i acc_s acc_l =
    if i >= n then (List.rev acc_s, acc_l)
    else
      let _, _, pre, acc_l' = promote_cell acc_l x i in
      go (i + 1) (List.rev_append pre acc_s) acc_l'
  in
  go 0 [] lenv

let pre_allocate_slots (lenv : list_env) (x : string) (extra : int) (fn_body : stmt)
    : stmt list * list_env =
  if extra <= 0 then ([], lenv)
  else
    let info = get_list lenv x in
    let old_cap = List.length info.l_cells in
    let len_pre, len_reg, len_bits =
      match info.l_len_reg with
      | Some lr -> ([], lr, info.l_len_bits)
      | None ->
          let max_cap = old_cap + count_appends x fn_body in
          let lbits = bits_for_limit max_cap in
          let lr = len_reg_name x in
          ([Let (lr, lbits, Int old_cap, false)], lr, lbits)
    in
    let b = list_cell_bits info None in
    let new_cells, new_lets =
      let rec mk k cs ls =
        if k >= old_cap + extra then (List.rev cs, List.rev ls)
        else
          let r = cell_reg_name x k in
          mk (k + 1) (CReg (r, b) :: cs) (Let (r, b, Int 0, false) :: ls)
      in
      mk old_cap [] []
    in
    let info' =
      { info with
        l_cells = info.l_cells @ new_cells;
        l_len_reg = Some len_reg;
        l_len_bits = len_bits;
      }
    in
    (len_pre @ new_lets, set_list lenv x info')

let rec optimize_expr (cenv : const_env) (lenv : list_env) (e : expr) : expr =
  let opt = optimize_expr cenv lenv in
  match e with
  | Int n -> Int n
  | Var x ->
      (match List.assoc_opt x cenv with
       | Some v -> Int v
       | None -> Var x)
  | Len x ->
      let info = get_list lenv x in
      (match info.l_len_reg with
       | None -> Int (List.length info.l_cells)
       | Some lr -> Var lr)
  | Index (x, idx) ->
      let info = get_list lenv x in
      let idx' = opt idx in
      (match idx' with
       | Int i ->
           check_bounds x i info;
           let v_expr =
             match List.nth info.l_cells i with
             | CConst v -> Int v
             | CReg (r, _) -> Var r
           in
           (match info.l_len_reg with
            | None -> v_expr
            | Some _ when i < info.l_min_len -> v_expr
            | Some lr -> opt (Mul (Lt (Int i, Var lr), v_expr)))
       | _ ->
           let term k c =
             let v_expr =
               match c with
               | CConst v -> Int v
               | CReg (r, _) -> Var r
             in
             let cond =
               match info.l_len_reg with
               | None -> Eq (idx', Int k)
               | Some _ when k < info.l_min_len -> Eq (idx', Int k)
               | Some lr -> And (Eq (idx', Int k), Lt (Int k, Var lr))
             in
             opt (Mul (cond, v_expr))
           in
           List.mapi term info.l_cells
           |> List.fold_left (fun acc t -> opt (Add (acc, t))) (Int 0))
  | Not a ->
      (match opt a with
       | Int n -> Int (if n = 0 then 1 else 0)
       | a' -> Not a')
  | Add (a, b) ->
      (match opt a, opt b with
       | Int x, Int y -> Int (x + y)
       | Int 0, b' -> b'
       | a', Int 0 -> a'
       | a', b' -> Add (a', b'))
  | Sub (a, b) ->
      (match opt a, opt b with
       | Int x, Int y -> Int (x - y)
       | a', Int 0 -> a'
       | a', b' -> Sub (a', b'))
  | Mul (a, b) ->
      (match opt a, opt b with
       | Int x, Int y -> Int (x * y)
       | Int 0, _ | _, Int 0 -> Int 0
       | Int 1, b' -> b'
       | a', Int 1 -> a'
       | a', b' -> Mul (a', b'))
  | Div (a, b) ->
      (match opt a, opt b with
       | Int _, Int 0 -> failwith "Division by zero (compile-time)"
       | Int x, Int y -> Int (x / y)
       | a', Int 1 -> a'
       | a', b' -> Div (a', b'))
  | Mod (a, b) ->
      (match opt a, opt b with
       | Int _, Int 0 -> failwith "Modulo by zero (compile-time)"
       | Int x, Int y -> Int (x mod y)
       | a', b' -> Mod (a', b'))
  | Xor (a, b) ->
      (match opt a, opt b with
       | Int x, Int y -> Int (x lxor y)
       | Int 0, b' -> b'
       | a', Int 0 -> a'
       | a', b' -> Xor (a', b'))
  | Eq (a, b) ->
      (match opt a, opt b with
       | Int x, Int y -> Int (if x = y then 1 else 0)
       | a', b' -> Eq (a', b'))
  | Neq (a, b) ->
      (match opt a, opt b with
       | Int x, Int y -> Int (if x <> y then 1 else 0)
       | a', b' -> Neq (a', b'))
  | Lt (a, b) ->
      (match opt a, opt b with
       | Int x, Int y -> Int (if x < y then 1 else 0)
       | a', b' -> Lt (a', b'))
  | Gt (a, b) ->
      (match opt a, opt b with
       | Int x, Int y -> Int (if x > y then 1 else 0)
       | a', b' -> Gt (a', b'))
  | Le (a, b) ->
      (match opt a, opt b with
       | Int x, Int y -> Int (if x <= y then 1 else 0)
       | a', b' -> Le (a', b'))
  | Ge (a, b) ->
      (match opt a, opt b with
       | Int x, Int y -> Int (if x >= y then 1 else 0)
       | a', b' -> Ge (a', b'))
  | And (a, b) ->
      (match opt a, opt b with
       | Int 0, _ | _, Int 0 -> Int 0
       | Int _, Int y -> Int (if y <> 0 then 1 else 0)
       | a', b' -> And (a', b'))
  | Or (a, b) ->
      (match opt a, opt b with
       | Int x, Int y -> Int (if x <> 0 || y <> 0 then 1 else 0)
       | Int 0, b' -> b'
       | a', Int 0 -> a'
       | a', b' -> Or (a', b'))

let rec modified_vars (s : stmt) : string list =
  match s with
  | AddTo (x, _) | SubFrom (x, _) | XorWith (x, _) -> [x]
  | Swap (x, y) -> [x; y]
  | Call (_, args) -> args
  | Seq (s1, s2) -> modified_vars s1 @ modified_vars s2
  | If (_, _, t, e) -> modified_vars t @ modified_vars e
  | While (_, _, _, _, body) -> modified_vars body
  | StoreBool _ | Let _ | LetList _ | ListAppend _
  | ListAddTo _ | ListSubFrom _ | ListXorWith _ | ListSwap _ -> []

let rec used_vars_expr (e : expr) : string list =
  match e with
  | Int _ -> []
  | Var x | Len x -> [x]
  | Index (x, i) -> x :: used_vars_expr i
  | Not a -> used_vars_expr a
  | Add (a, b) | Sub (a, b) | Mul (a, b) | Div (a, b) | Mod (a, b)
  | Xor (a, b) | Eq (a, b) | Neq (a, b) | Lt (a, b) | Gt (a, b)
  | Le (a, b) | Ge (a, b) | And (a, b) | Or (a, b) ->
      used_vars_expr a @ used_vars_expr b

let used_vars_lval = function
  | LVar x -> [x]
  | LIndex (x, i) -> x :: used_vars_expr i

let rec used_vars_stmt (s : stmt) : string list =
  match s with
  | AddTo (x, e) | SubFrom (x, e) | XorWith (x, e) ->
      x :: used_vars_expr e
  | Swap (x, y) -> [x; y]
  | Call (_, args) -> args
  | StoreBool (_, e) -> used_vars_expr e
  | Seq (s1, s2) -> used_vars_stmt s1 @ used_vars_stmt s2
  | If (_, c, t, e) -> used_vars_expr c @ used_vars_stmt t @ used_vars_stmt e
  | While (_, _, c, _, body) -> used_vars_expr c @ used_vars_stmt body
  | Let (_, _, e, _) -> used_vars_expr e
  | LetList (_, _, es, _) -> List.concat_map used_vars_expr es
  | ListAppend (x, i, _, e, _) -> x :: used_vars_expr i @ used_vars_expr e
  | ListAddTo (x, i, e) | ListSubFrom (x, i, e) | ListXorWith (x, i, e) ->
      x :: used_vars_expr i @ used_vars_expr e
  | ListSwap (a, b) -> used_vars_lval a @ used_vars_lval b

let pre_prepare_lists
    (cenv : const_env)
    (lenv : list_env)
    (fn_body : stmt)
    (stmts : stmt list)
    (while_mult : int) : stmt list * list_env =
  let pre_acc = ref [] in
  let lenv_ref = ref lenv in
  let emit ss = pre_acc := !pre_acc @ ss in
  List.iter
    (fun (x, _) ->
      let extra =
        while_mult
        * List.fold_left (fun m s -> max m (count_appends x s)) 0 stmts
      in
      if extra > 0 then (
        let pre, lenv' = pre_allocate_slots !lenv_ref x extra fn_body in
        emit pre;
        lenv_ref := lenv'))
    lenv;
  let mark_idx x idx =
    if List.mem_assoc x !lenv_ref then
      let idx' = optimize_expr cenv !lenv_ref idx in
      let pre, lenv' =
        match idx' with
        | Int i ->
            let _, _, p, l' = promote_cell !lenv_ref x i in
            (p, l')
        | _ -> promote_all_cells !lenv_ref x
      in
      emit pre;
      lenv_ref := lenv'
  in
  let rec scan = function
    | Seq (s1, s2) -> scan s1; scan s2
    | If (_, _, t, e) -> scan t; scan e
    | While (_, _, _, _, body) -> scan body
    | ListAddTo (x, i, _) | ListSubFrom (x, i, _) | ListXorWith (x, i, _) ->
        mark_idx x i
    | ListSwap (a, b) ->
        (match a with LIndex (x, i) -> mark_idx x i | LVar _ -> ());
        (match b with LIndex (x, i) -> mark_idx x i | LVar _ -> ())
    | _ -> ()
  in
  List.iter scan stmts;
  (!pre_acc, !lenv_ref)

let noop_stmt (dummy : string option) (lenv : list_env) : stmt =
  match dummy with
  | Some v -> AddTo (v, Int 0)
  | None ->
      let found =
        List.find_map
          (fun (_, info) ->
            match info.l_len_reg with
            | Some lr -> Some lr
            | None ->
                List.find_map
                  (function CReg (r, _) -> Some r | CConst _ -> None)
                  info.l_cells)
          lenv
      in
      (match found with
       | Some v -> AddTo (v, Int 0)
       | None -> failwith "Empty branch without any variable in scope")

let rec optimize_stmt
    (cenv : const_env)
    (lenv : list_env)
    (dummy : string option)
    (fn_body : stmt)
    (in_branch : bool)
    (s : stmt) : stmt list * list_env =
  let opt_e = optimize_expr cenv lenv in
  match s with
  | AddTo (x, e) ->
      (match opt_e e with Int 0 -> ([], lenv) | e' -> ([AddTo (x, e')], lenv))
  | SubFrom (x, e) ->
      (match opt_e e with Int 0 -> ([], lenv) | e' -> ([SubFrom (x, e')], lenv))
  | XorWith (x, e) ->
      (match opt_e e with Int 0 -> ([], lenv) | e' -> ([XorWith (x, e')], lenv))
  | Swap (x, y) ->
      if x = y then ([], lenv) else ([Swap (x, y)], lenv)
  | Call (f, args) ->
      ([Call (f, args)], lenv)
  | StoreBool (b, e) ->
      ([StoreBool (b, opt_e e)], lenv)
  | Let (x, bits, e, rev) ->
      ([Let (x, bits, opt_e e, rev)], lenv)
  | LetList (x, bits_opt, es, false) ->
      let b = match bits_opt with Some b -> b | None -> default_list_bits in
      let cells, lets =
        es
        |> List.mapi (fun i e ->
               match opt_e e with
               | Int v -> (CConst v, None)
               | e' ->
                   let r = cell_reg_name x i in
                   (CReg (r, b), Some (Let (r, b, e', false))))
        |> List.split
      in
      let lets = List.filter_map (fun z -> z) lets in
      let init_len = List.length cells in
      let info =
        { l_bits = bits_opt;
          l_cells = cells;
          l_min_len = init_len;
          l_len_reg = None;
          l_len_bits = 0;
        }
      in
      (lets, set_list lenv x info)
  | LetList (_, _, _, true) ->
      failwith "Internal error: unexpected reversed LetList"
  | ListAppend (x, idx, bits_opt, e, false) ->
      let info = get_list lenv x in
      let idx' = opt_e idx in
      let e' = opt_e e in
      (match info.l_len_reg with
       | None ->
           let cur_len = List.length info.l_cells in
           (match idx' with
            | Int i when i = cur_len ->
                let new_cell, pre =
                  match e' with
                  | Int v -> (CConst v, [])
                  | _ ->
                      let b = list_cell_bits info bits_opt in
                      let r = cell_reg_name x i in
                      (CReg (r, b), [Let (r, b, e', false)])
                in
                let info' =
                  { info with
                    l_cells = info.l_cells @ [new_cell];
                    l_min_len = cur_len + 1;
                  }
                in
                (pre, set_list lenv x info')
            | Int i when i < cur_len ->
                failwith
                  (Printf.sprintf
                     "Cell %s[%d] already exists; use +=, -=, ^= or :=" x i)
            | Int i ->
                failwith
                  (Printf.sprintf
                     "Cannot create gap at %s[%d] (current length is %d)"
                     x i cur_len)
            | _ ->
                failwith
                  (Printf.sprintf
                     "Dynamic append index on static list %s must equal #%s" x x))
       | Some lr ->
           let pre_ext, info, lenv =
             if not in_branch then
               match idx' with
               | Var r when r = lr ->
                   let p, l' = pre_allocate_slots lenv x 1 fn_body in
                   (p, get_list l' x, l')
               | Int i when i = List.length info.l_cells ->
                   let p, l' = pre_allocate_slots lenv x 1 fn_body in
                   (p, get_list l' x, l')
               | _ -> ([], info, lenv)
             else
               ([], info, lenv)
           in
           let cap = List.length info.l_cells in
           let indices =
             match idx' with
             | Int i ->
                 if i < info.l_min_len then
                   failwith
                     (Printf.sprintf
                        "Cell %s[%d] already exists; use +=, -=, ^= or :=" x i);
                 if i >= cap then
                   failwith
                     (Printf.sprintf
                        "Append index %s[%d] exceeds capacity %d" x i cap);
                 [i]
             | _ ->
                 List.init (cap - info.l_min_len) (fun off -> info.l_min_len + off)
           in
           let writes =
             List.map
               (fun k ->
                 let r =
                   match List.nth info.l_cells k with
                   | CReg (r, _) -> r
                   | CConst _ -> failwith "Internal error: append slot not promoted"
                 in
                 If (None, Eq (Var lr, Int k), AddTo (r, e'), AddTo (r, Int 0)))
               indices
           in
           (pre_ext @ writes @ [AddTo (lr, Int 1)], lenv))
  | ListAppend (_, _, _, _, true) ->
      failwith "Internal error: unexpected reversed ListAppend"
  | ListAddTo (x, idx, e)
  | ListSubFrom (x, idx, e)
  | ListXorWith (x, idx, e) ->
      let idx' = opt_e idx in
      let e' = opt_e e in
      let make_op r rhs =
        match s with
        | ListAddTo _ -> AddTo (r, rhs)
        | ListSubFrom _ -> SubFrom (r, rhs)
        | ListXorWith _ -> XorWith (r, rhs)
        | _ -> assert false
      in
      (match e' with
       | Int 0 -> ([], lenv)
       | _ ->
           match idx' with
           | Int i ->
               let info = get_list lenv x in
               check_bounds x i info;
               (match List.nth info.l_cells i, e', info.l_len_reg with
                | CConst v, Int dv, None ->
                    let b = list_cell_bits info None in
                    let raw =
                      match s with
                      | ListAddTo _ -> v + dv
                      | ListSubFrom _ -> v - dv
                      | ListXorWith _ -> v lxor dv
                      | _ -> assert false
                    in
                    let v' = mask_bits b raw in
                    let info' =
                      { info with
                        l_cells = list_replace_nth info.l_cells i (CConst v');
                      }
                    in
                    ([], set_list lenv x info')
                | _ ->
                    let r, _, pre, lenv' = promote_cell lenv x i in
                    let info' = get_list lenv' x in
                    let upd =
                      match info'.l_len_reg with
                      | Some lr when i >= info'.l_min_len ->
                          If (None, Lt (Int i, Var lr), make_op r e', AddTo (r, Int 0))
                      | _ -> make_op r e'
                    in
                    (pre @ [upd], lenv'))
           | _ ->
               let pre, lenv' = promote_all_cells lenv x in
               let info = get_list lenv' x in
               let branches =
                 List.mapi
                   (fun k c ->
                     match c with
                     | CConst _ -> assert false
                     | CReg (r, _) ->
                         let cond =
                           match info.l_len_reg with
                           | None -> Eq (idx', Int k)
                           | Some _ when k < info.l_min_len -> Eq (idx', Int k)
                           | Some lr -> And (Eq (idx', Int k), Lt (Int k, Var lr))
                         in
                         If (None, cond, make_op r e', AddTo (r, Int 0)))
                   info.l_cells
               in
               (pre @ branches, lenv'))
  | ListSwap (a, b) ->
      let len_guard info k cond =
        match info.l_len_reg with
        | Some lr when k >= info.l_min_len -> And (cond, Lt (Int k, Var lr))
        | _ -> cond
      in
      (match a, b with
       | LVar x, LVar y ->
           if x = y then ([], lenv) else ([Swap (x, y)], lenv)
       | LVar v, LIndex (x, idx) | LIndex (x, idx), LVar v ->
           let idx' = opt_e idx in
           (match idx' with
            | Int i ->
                let r, _, pre, lenv' = promote_cell lenv x i in
                let info = get_list lenv' x in
                let sw =
                  if r = v then []
                  else
                    match info.l_len_reg with
                    | Some lr when i >= info.l_min_len ->
                        [If (None, Lt (Int i, Var lr), Swap (v, r), AddTo (v, Int 0))]
                    | _ -> [Swap (v, r)]
                in
                (pre @ sw, lenv')
            | _ ->
                let pre, lenv' = promote_all_cells lenv x in
                let info = get_list lenv' x in
                let branches =
                  List.mapi
                    (fun k c ->
                      match c with
                      | CConst _ -> assert false
                      | CReg (r, _) ->
                          let cond =
                            match info.l_len_reg with
                            | None -> Eq (idx', Int k)
                            | Some _ when k < info.l_min_len -> Eq (idx', Int k)
                            | Some lr -> And (Eq (idx', Int k), Lt (Int k, Var lr))
                          in
                          If (None, cond, Swap (v, r), AddTo (v, Int 0)))
                    info.l_cells
                in
                (pre @ branches, lenv'))
       | LIndex (x, i1), LIndex (y, i2) ->
           let i1' = opt_e i1 in
           let i2' = opt_e i2 in
           (match i1', i2' with
            | Int k1, Int k2 ->
                if x = y && k1 = k2 then ([], lenv)
                else
                  let ix = get_list lenv x and iy = get_list lenv y in
                  check_bounds x k1 ix; check_bounds y k2 iy;
                  (match List.nth ix.l_cells k1, List.nth iy.l_cells k2, ix.l_len_reg, iy.l_len_reg with
                   | CConst v1, CConst v2, None, None ->
                       let lenv1 =
                         set_list lenv x
                           { ix with l_cells = list_replace_nth ix.l_cells k1 (CConst v2) }
                       in
                       let iy' = get_list lenv1 y in
                       let lenv2 =
                         set_list lenv1 y
                           { iy' with l_cells = list_replace_nth iy'.l_cells k2 (CConst v1) }
                       in
                       ([], lenv2)
                   | _ ->
                       let r1, _, pre1, lenv1 = promote_cell lenv x k1 in
                       let r2, _, pre2, lenv2 = promote_cell lenv1 y k2 in
                       let ix' = get_list lenv2 x and iy' = get_list lenv2 y in
                       let cond_opt =
                         let gs =
                           (match ix'.l_len_reg with
                            | Some lr when k1 >= ix'.l_min_len -> [Lt (Int k1, Var lr)]
                            | _ -> [])
                           @
                           (match iy'.l_len_reg with
                            | Some lr when k2 >= iy'.l_min_len -> [Lt (Int k2, Var lr)]
                            | _ -> [])
                         in
                         match gs with
                         | [] -> None
                         | [g] -> Some g
                         | [g1; g2] -> Some (And (g1, g2))
                         | _ -> assert false
                       in
                       let sw =
                         match cond_opt with
                         | None -> Swap (r1, r2)
                         | Some g -> If (None, g, Swap (r1, r2), AddTo (r1, Int 0))
                       in
                       (pre1 @ pre2 @ [sw], lenv2))
            | _ ->
                let pre1, lenv1 = promote_all_cells lenv x in
                let pre2, lenv2 =
                  if x = y then ([], lenv1) else promote_all_cells lenv1 y
                in
                let ix = get_list lenv2 x and iy = get_list lenv2 y in
                let n1 = List.length ix.l_cells and n2 = List.length iy.l_cells in
                let rec mk_pairs k1 acc =
                  if k1 >= n1 then List.rev acc
                  else
                    let start2 = if x = y then k1 + 1 else 0 in
                    let rec inner k2 acc2 =
                      if k2 >= n2 then acc2
                      else
                        let r1 =
                          match List.nth ix.l_cells k1 with
                          | CReg (r, _) -> r | CConst _ -> assert false
                        and r2 =
                          match List.nth iy.l_cells k2 with
                          | CReg (r, _) -> r | CConst _ -> assert false
                        in
                        let base_cond =
                          if x = y then
                            Or (And (Eq (i1', Int k1), Eq (i2', Int k2)),
                                And (Eq (i1', Int k2), Eq (i2', Int k1)))
                          else
                            And (Eq (i1', Int k1), Eq (i2', Int k2))
                        in
                        let cond = base_cond |> len_guard ix k1 |> len_guard iy k2 in
                        let st = If (None, cond, Swap (r1, r2), AddTo (r1, Int 0)) in
                        inner (k2 + 1) (st :: acc2)
                    in
                    mk_pairs (k1 + 1) (inner start2 acc)
                in
                (pre1 @ pre2 @ mk_pairs 0 [], lenv2)))
  | Seq (s1, s2) ->
      let ss1, lenv1 = optimize_stmt cenv lenv dummy fn_body in_branch s1 in
      let ss2, lenv2 = optimize_stmt cenv lenv1 dummy fn_body in_branch s2 in
      (ss1 @ ss2, lenv2)
  | If (b, c, t, e) ->
      let c' = opt_e c in
      (match c' with
       | Int 0 -> optimize_stmt cenv lenv dummy fn_body in_branch e
       | Int _ -> optimize_stmt cenv lenv dummy fn_body in_branch t
       | _ ->
           let pre, lenv_pre = pre_prepare_lists cenv lenv fn_body [t; e] 1 in
           let c'' = optimize_expr cenv lenv_pre c in
           let list_regs =
             List.concat_map
               (fun (_, info) ->
                 let rs =
                   List.filter_map
                     (function CReg (r, _) -> Some r | CConst _ -> None)
                     info.l_cells
                 in
                 match info.l_len_reg with Some lr -> lr :: rs | None -> rs)
               lenv_pre
           in
           let mods = modified_vars t @ modified_vars e @ list_regs in
           let cenv' = List.filter (fun (k, _) -> not (List.mem k mods)) cenv in
           let ts, _ = optimize_stmt cenv' lenv_pre dummy fn_body true t in
           let es, _ = optimize_stmt cenv' lenv_pre dummy fn_body true e in
           (match seq_of_list ts, seq_of_list es with
            | None, None -> (pre, lenv_pre)
            | Some t', None -> (pre @ [If (b, c'', t', noop_stmt dummy lenv_pre)], lenv_pre)
            | None, Some e' -> (pre @ [If (b, c'', noop_stmt dummy lenv_pre, e')], lenv_pre)
            | Some t', Some e' -> (pre @ [If (b, c'', t', e')], lenv_pre)))
  | While (w, rev, c, lim, body) ->
      let pre_check = opt_e c in
      (match pre_check with
       | Int 0 -> ([], lenv)
       | _ ->
           let pre, lenv_pre = pre_prepare_lists cenv lenv fn_body [body] lim in
           let list_regs =
             List.concat_map
               (fun (_, info) ->
                 let rs =
                   List.filter_map
                     (function CReg (r, _) -> Some r | CConst _ -> None)
                     info.l_cells
                 in
                 match info.l_len_reg with Some lr -> lr :: rs | None -> rs)
               lenv_pre
           in
           let mods = modified_vars body @ list_regs in
           let cenv' = List.filter (fun (k, _) -> not (List.mem k mods)) cenv in
           let c' = optimize_expr cenv' lenv_pre c in
           (match c' with
            | Int 0 -> (pre, lenv_pre)
            | _ ->
                let bs, _ = optimize_stmt cenv' lenv_pre dummy fn_body true body in
                (match seq_of_list bs with
                 | None -> (pre, lenv_pre)
                 | Some body' -> (pre @ [While (w, rev, c', lim, body')], lenv_pre))))

let optimize_fn (f : fn_def) : fn_def =
  let dummy = match f.params with (p, _) :: _ -> Some p | [] -> None in
  let ss1, _ = optimize_stmt [] [] dummy f.body false f.body in
  let body1 =
    match seq_of_list ss1 with
    | Some s -> s
    | None -> (match dummy with Some p -> AddTo (p, Int 0) | None -> f.body)
  in
  let rec drop_dead_lets (used_after : string list) (s : stmt) : stmt option * string list =
    match s with
    | Seq (s1, s2) ->
        let s2', used2 = drop_dead_lets used_after s2 in
        let s1', used1 = drop_dead_lets used2 s1 in
        let res =
          match s1', s2' with
          | None, None -> None
          | Some a, None -> Some a
          | None, Some b -> Some b
          | Some a, Some b -> Some (Seq (a, b))
        in
        (res, used1)
    | Let (x, bits, e, false) ->
        if not (List.mem x used_after) then
          (None, used_after)
        else
          (Some (Let (x, bits, e, false)), used_vars_expr e @ used_after)
    | other ->
        (Some other, used_vars_stmt other @ used_after)
  in
  let body2, _ = drop_dead_lets [] body1 in
  { f with body = (match body2 with Some s -> s | None -> body1) }

let optimize (prog : program) : program =
  List.map optimize_fn prog

let get_var env name =
  match List.assoc_opt name env with
  | Some v -> v
  | None -> failwith ("Undefined variable: " ^ name)

let set_var env name value =
  let _, bits = get_var env name in
  let v = mask_bits bits value in
  (name, (v, bits)) :: List.remove_assoc name env

let ensure_var env vname expected_bits =
  match List.assoc_opt vname env with
  | Some (_, bits) ->
      if bits <> expected_bits then
        failwith
          (Printf.sprintf "Aux variable %s must be %d bits, got %d"
             vname expected_bits bits);
      env
  | None -> (vname, (0, expected_bits)) :: env

let rec contains_var name = function
  | Int _ -> false
  | Var x -> x = name
  | Not a -> contains_var name a
  | Add (a, b) | Sub (a, b) | Mul (a, b) | Div (a, b) | Xor (a, b) | Mod (a,b)
  | Eq (a, b) | Neq (a, b) | Lt (a, b) | Gt (a, b) | Le (a, b) | Ge (a, b)
  | And (a, b) | Or (a, b) ->
      contains_var name a || contains_var name b
  | Index (x, i) -> x = name || contains_var name i
  | Len _ -> false

let rec eval_expr env = function
  | Int n -> n
  | Var x -> fst (get_var env x)
  | Not a -> if eval_expr env a = 0 then 1 else 0
  | And (a, b) -> if eval_expr env a <> 0 && eval_expr env b <> 0 then 1 else 0
  | Or (a, b)  -> if eval_expr env a <> 0 || eval_expr env b <> 0 then 1 else 0
  | Add (a, b) -> eval_expr env a + eval_expr env b
  | Sub (a, b) -> eval_expr env a - eval_expr env b
  | Mul (a, b) -> eval_expr env a * eval_expr env b
  | Div (a, b) ->
      let vb = eval_expr env b in
      if vb = 0 then failwith "Division by zero"
      else eval_expr env a / vb
  | Xor (a, b) -> eval_expr env a lxor eval_expr env b
  | Eq (a, b)  -> if eval_expr env a = eval_expr env b then 1 else 0
  | Neq (a, b) -> if eval_expr env a <> eval_expr env b then 1 else 0
  | Lt (a, b)  -> if eval_expr env a < eval_expr env b then 1 else 0
  | Gt (a, b)  -> if eval_expr env a > eval_expr env b then 1 else 0
  | Le (a, b)  -> if eval_expr env a <= eval_expr env b then 1 else 0
  | Ge (a, b)  -> if eval_expr env a >= eval_expr env b then 1 else 0
  | Mod (a, b) ->
      let vb = eval_expr env b in
      if vb = 0 then failwith "Modulo by zero"
      else eval_expr env a mod vb
  | Index _ | Len _ ->
      failwith "Internal error: list expression not lowered by optimize"

let eval_bool env e =
  if eval_expr env e <> 0 then 1 else 0

(* Deterministyczne nadawanie nazw $<funkcja>_b<idx> oraz $<funkcja>_w<idx> *)
let assign_bool_vars (prog : program) : program =
  List.map
    (fun f ->
      let next_b = ref 0 in
      let next_w = ref 0 in
      let free_if_b = ref [] in
      let fresh_b () =
        let name = Printf.sprintf "$%s_b%d" f.name !next_b in
        incr next_b;
        name
      in
      let alloc_if_b () =
        match !free_if_b with
        | b :: rest ->
            free_if_b := rest;
            b
        | [] -> fresh_b ()
      in
      let release_if_b b =
        free_if_b := b :: !free_if_b
      in
      let fresh_w () =
        let name = Printf.sprintf "$%s_w%d" f.name !next_w in
        incr next_w;
        name
      in
      let rec go = function
        | (AddTo _ | SubFrom _ | XorWith _ | Swap _ | Call _ | Let _) as s -> s
        | Seq (s1, s2) ->
            let s1' = go s1 in
            let s2' = go s2 in
            Seq (s1', s2')
        | If (_, cond, t, e) ->
            let b = alloc_if_b () in
            let t' = go t in
            let e' = go e in
            release_if_b b;
            If (Some b, cond, t', e')
        | StoreBool (_, cond) ->
            let b = fresh_b () in
            StoreBool (Some b, cond)
        | While (_, rev, cond, lim, body) ->
            let _ = bits_for_limit lim in
            let w = fresh_w () in
            let body' = go body in
            While (Some w, rev, cond, lim, body')
        | LetList _ | ListAppend _ | ListAddTo _ | ListSubFrom _
        | ListXorWith _ | ListSwap _ ->
            failwith "Internal error: list statement not lowered by optimize"
      in
      { f with body = go f.body })
    prog

let parse_aux_key name =
  match String.rindex_opt name '_' with
  | Some i when i + 2 < String.length name ->
      let kind =
        match name.[i + 1] with
        | 'b' -> 0
        | 'w' -> 1
        | _ -> 2
      in
      let idx =
        try int_of_string (String.sub name (i + 2) (String.length name - i - 2))
        with Failure _ -> max_int
      in
      (kind, idx, name)
  | _ -> (2, max_int, name)

let collect_aux_vars (s : stmt) : (string * int) list =
  let rec go acc = function
    | AddTo _ | SubFrom _ | XorWith _ | Swap _ | Call _ | Let _ -> acc
    | LetList _ | ListAppend _ | ListAddTo _ | ListSubFrom _
    | ListXorWith _ | ListSwap _ -> acc
    | Seq (s1, s2) -> go (go acc s1) s2
    | If (Some b, _, t, e) -> go (go ((b, 1) :: acc) t) e
    | If (None, _, t, e) -> go (go acc t) e
    | StoreBool (Some b, _) -> (b, 1) :: acc
    | StoreBool (None, _) -> acc
    | While (Some w, _, _, lim, body) -> go ((w, bits_for_limit lim) :: acc) body
    | While (None, _, _, _, body) -> go acc body
  in
  go [] s
  |> List.sort_uniq (fun (a, _) (b, _) -> compare (parse_aux_key a) (parse_aux_key b))


let collect_unlet_vars (s : stmt) : (string * int) list =
  let rec go acc = function
    | AddTo _ | SubFrom _ | XorWith _ | Swap _ | Call _ | StoreBool _ -> acc
    | LetList _ | ListAppend _ | ListAddTo _ | ListSubFrom _
    | ListXorWith _ | ListSwap _ -> acc
    | Seq (s1, s2) -> go (go acc s1) s2
    | If (_, _, t, e) -> go (go acc t) e
    | While (_, _, _, _, body) -> go acc body
    | Let (x, bits, _, true) -> (x, bits) :: acc
    | Let (_, _, _, false) -> acc
  in
  go [] s
  |> List.rev
  |> List.sort_uniq (fun (a, _) (b, _) -> compare a b)

let find_fn prog name =
  match List.find_opt (fun f -> f.name = name) prog with
  | Some f -> f
  | None -> failwith ("Undefined function: " ^ name)

let rec exec_stmt prog env = function
  | AddTo (x, e) ->
      if contains_var x e then
        failwith ("Non-reversible update: " ^ x ^ " appears on RHS of +=");
      let vx, _ = get_var env x in
      let ve = eval_expr env e in
      set_var env x (vx + ve)
  | SubFrom (x, e) ->
      if contains_var x e then
        failwith ("Non-reversible update: " ^ x ^ " appears on RHS of -=");
      let vx, _ = get_var env x in
      let ve = eval_expr env e in
      set_var env x (vx - ve)
  | XorWith (x, e) ->
      if contains_var x e then
        failwith ("Non-reversible update: " ^ x ^ " appears on RHS of ^=");
      let vx, _ = get_var env x in
      let ve = eval_expr env e in
      set_var env x (vx lxor ve)
  | Swap (x, y) ->
      let vx, bx = get_var env x in
      let vy, by = get_var env y in
      if bx <> by then
        failwith (Printf.sprintf "Swap bit-width mismatch: %s (%d) vs %s (%d)" x bx y by);
      let env = set_var env x vy in
      set_var env y vx
  | Seq (s1, s2) ->
      let env' = exec_stmt prog env s1 in
      exec_stmt prog env' s2
  | StoreBool (Some bname, cond) ->
      let env = ensure_var env bname 1 in
      let cbit = eval_bool env cond in
      let vb = fst (get_var env bname) in
      set_var env bname (vb lxor cbit)
  | StoreBool (None, _) ->
      failwith "Internal error: unassigned boolean variable in boolean statement"
  | If (Some bname, cond, then_s, else_s) ->
      let env = ensure_var env bname 1 in
      let cbit_before = eval_bool env cond in
      let vb_before = fst (get_var env bname) in
      let env = set_var env bname (vb_before lxor cbit_before) in
      let env' =
        if fst (get_var env bname) <> 0 then exec_stmt prog env then_s
        else exec_stmt prog env else_s
      in
      let cbit_after = eval_bool env' cond in
      let vb_after = fst (get_var env' bname) in
      let env'' = set_var env' bname (vb_after lxor cbit_after) in
      if cbit_before <> cbit_after then
        failwith "Non-reversible if: condition changed during branch execution";
      env''
  | If (None, _, _, _) ->
      failwith "Internal error: unassigned boolean variable in if"
  | While (Some wname, false, cond, limit, body) ->
      let wbits = bits_for_limit limit in
      let env = ensure_var env wname wbits in
      let vw, _ = get_var env wname in
      if vw <> 0 then
        failwith
          (Printf.sprintf "While counter %s must be 0 on entry (got %d)" wname vw);
      let rec loop env steps =
        if steps >= limit || eval_bool env cond = 0 then set_var env wname steps
        else
          let env' = exec_stmt prog env body in
          loop env' (steps + 1)
      in
      loop env 0
  | While (Some wname, true, cond, limit, body) ->
      let wbits = bits_for_limit limit in
      let env = ensure_var env wname wbits in
      let steps, _ = get_var env wname in
      if steps > limit then
        failwith
          (Printf.sprintf "While counter %s=%d exceeds limit %d" wname steps limit);
      if steps < limit && eval_bool env cond <> 0 then
        failwith
          (Printf.sprintf
             "Non-reversible while: counter %s=%d < %d but condition is still true on exit"
             wname steps limit);
      let rec unloop env k =
        if k = 0 then set_var env wname 0
        else
          let env' = exec_stmt prog env body in
          if eval_bool env' cond = 0 then
            failwith
              (Printf.sprintf
                 "Non-reversible while: condition is false after undoing step (remaining %d)"
                 (k - 1));
          unloop env' (k - 1)
      in
      unloop env steps
  | While (None, _, _, _, _) ->
      failwith "Internal error: unassigned counter variable in while"
  | Call (fname, arg_names) ->
      let f = find_fn prog fname in
      if List.length f.params <> List.length arg_names then
        failwith ("Arity mismatch in call to " ^ fname);
      let rec check_dup seen = function
        | [] -> ()
        | a :: rest ->
            if List.mem a seen then
              failwith
                (Printf.sprintf "Aliased argument %s in call to %s" a fname);
            check_dup (a :: seen) rest
      in
      check_dup [] arg_names;
      let local_env =
        List.map2
          (fun (pname, pbits) aname ->
            let aval, abits = get_var env aname in
            if abits <> pbits then
              failwith
                (Printf.sprintf "Bit-width mismatch for arg %s in call to %s: got %d, expected %d"
                   aname fname abits pbits);
            (pname, (aval, pbits)))
          f.params arg_names
      in
      let local_env' = exec_stmt prog local_env f.body in
      let param_names = List.map fst f.params in
      List.iter
        (fun (name, (v, _)) ->
          if String.length name > 0 && name.[0] = '$' then (
            if v <> 0 then
              failwith
                (Printf.sprintf "Helper function %s left non-zero aux variable %s = %d"
                   fname name v))
          else if not (List.mem name param_names) then
            failwith
              (Printf.sprintf "Helper function %s leaked local variable %s = %d"
                 fname name v))
        local_env';
      List.fold_left2
        (fun acc (pname, _) aname ->
          let new_val, _ = get_var local_env' pname in
          set_var acc aname new_val)
        env f.params arg_names
  | Let (x, bits, e, false) ->
      if List.mem_assoc x env then
        failwith ("Variable already declared in scope: " ^ x);
      if contains_var x e then
        failwith ("Non-reversible let: " ^ x ^ " appears in its own initializer");
      let v = mask_bits bits (eval_expr env e) in
      (x, (v, bits)) :: env
  | Let (x, bits, e, true) ->
      let vx, vbits = get_var env x in
      if vbits <> bits then
        failwith
          (Printf.sprintf "Bit-width mismatch in un-let %s: got %d, expected %d"
             x vbits bits);
      if contains_var x e then
        failwith ("Non-reversible un-let: " ^ x ^ " appears in its own initializer");
      let expected = mask_bits bits (eval_expr env e) in
      if vx <> expected then
        failwith
          (Printf.sprintf "Non-reversible un-let %s: expected %d, got %d"
             x expected vx);
      List.remove_assoc x env
  | LetList _ | ListAppend _ | ListAddTo _ | ListSubFrom _
  | ListXorWith _ | ListSwap _ ->
      failwith "Internal error: list statement not lowered by optimize"


let eval (prog : program) (args : int list) : res =
  let main_fn = find_fn prog "main" in
  let aux_vars = collect_aux_vars main_fn.body @ collect_unlet_vars main_fn.body in
  let n_params = List.length main_fn.params in
  let n_aux = List.length aux_vars in
  let n_args = List.length args in
  let param_args, aux_args =
    if n_args >= n_params && n_args <= n_params + n_aux then
      let rec split k acc = function
        | rest when k = 0 -> (List.rev acc, rest)
        | x :: rest -> split (k - 1) (x :: acc) rest
        | [] -> failwith "Unexpected argument list"
      in
      let p_args, given_aux = split n_params [] args in
      let missing = n_aux - List.length given_aux in
      (p_args, given_aux @ List.init missing (fun _ -> 0))
    else
      failwith
        (Printf.sprintf "main expects between %d and %d arguments (with aux $-vars), got %d"
           n_params (n_params + n_aux) n_args)
  in
  let init_params =
    List.map2
      (fun (name, bits) v -> (name, (mask_bits bits v, bits)))
      main_fn.params param_args
  in
  let init_aux =
    List.map2
      (fun (name, bits) v -> (name, (mask_bits bits v, bits)))
      aux_vars aux_args
  in
  let final_env = exec_stmt prog (init_params @ init_aux) main_fn.body in
let out_names =
    (List.map fst main_fn.params @ List.map fst aux_vars)
    |> List.filter (fun name -> List.mem_assoc name final_env)
  in
  let extra_lets =
    List.filter (fun (name, _) -> not (List.mem name out_names)) final_env
    |> List.map fst
    |> List.rev
  in
  List.map (fun name -> (name, fst (get_var final_env name))) (out_names @ extra_lets)
  
let string_of_res (r : res) : string =
  r
  |> List.map (fun (name, v) -> Printf.sprintf "%s = %d" name v)
  |> String.concat ", "

let rec invert_stmt = function
  | AddTo (x, e) -> SubFrom (x, e)
  | SubFrom (x, e) -> AddTo (x, e)
  | XorWith (x, e) -> XorWith (x, e)
  | Swap (x, y) -> Swap (x, y)
  | Call (f, args) -> Call (f, args)
  | Seq (s1, s2) -> Seq (invert_stmt s2, invert_stmt s1)
  | If (b, cond, then_s, else_s) ->
      If (b, cond, invert_stmt then_s, invert_stmt else_s)
  | StoreBool (b, cond) -> StoreBool (b, cond)
  | While (w, rev, cond, lim, body) ->
      While (w, not rev, cond, lim, invert_stmt body)
  | Let (x, bits, e, rev) -> Let (x, bits, e, not rev)
  | LetList _ | ListAppend _ | ListAddTo _ | ListSubFrom _
  | ListXorWith _ | ListSwap _ ->
      failwith "Internal error: list statement not lowered by optimize"

let invert (prog : program) : program =
  List.map (fun f -> { f with body = invert_stmt f.body }) prog
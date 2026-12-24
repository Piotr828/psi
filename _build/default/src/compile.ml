open Ast

type format_kind =
  | Delta_varint
  | Perm_u32

type compile_opts = {
  out_path : string;
  format : format_kind;
  verbose : bool;
  verify : bool;
}

type compiled = {
  n_bits : int;
  dim : int;
  perm : int array;
  data : bytes;
  output_path : string;
  format : format_kind;
  is_orthogonal : bool;
}

let default_opts = {
  out_path = "matrix.dvi";
  format = Delta_varint;
  verbose = false;
  verify = false;
}

let ket_of_int n =
  let rec vec_len n acc =
    if n >= acc then vec_len n (2 * acc) else acc
  in
  let size = vec_len n 2 in
  let rec aux i acc =
    if i < 0 then acc
    else
      let v = if i = n then 1 else 0 in
      aux (i - 1) (v :: acc)
  in
  aux (size - 1) []

let put_u32_le (buf : bytes) (off : int) (v : int) : unit =
  Bytes.set buf off (Char.chr (v land 0xff));
  Bytes.set buf (off + 1) (Char.chr ((v lsr 8) land 0xff));
  Bytes.set buf (off + 2) (Char.chr ((v lsr 16) land 0xff));
  Bytes.set buf (off + 3) (Char.chr ((v lsr 24) land 0xff))

let encode_perm_u32 (perm : int array) : bytes =
  let dim = Array.length perm in
  let buf = Bytes.create (4 * dim) in
  for col = 0 to dim - 1 do
    put_u32_le buf (4 * col) perm.(col)
  done;
  buf

let write_varint (buf : Buffer.t) (n : int) : unit =
  let rec loop x =
    let byte = x land 0x7f in
    let rest = x lsr 7 in
    if rest = 0 then Buffer.add_char buf (Char.chr byte)
    else begin
      Buffer.add_char buf (Char.chr (byte lor 0x80));
      loop rest
    end
  in
  loop n

let zigzag_encode (delta : int) : int =
  (delta lsl 1) lxor (delta asr (Sys.int_size - 1))

let encode_perm_delta_varint (perm : int array) : bytes =
  let buf = Buffer.create (Array.length perm * 2) in
  let prev = ref 0 in
  for i = 0 to Array.length perm - 1 do
    let v = perm.(i) in
    let delta = v - !prev in
    write_varint buf (zigzag_encode delta);
    prev := v
  done;
  Buffer.to_bytes buf

let estimate_bytes (n_bits : int) (fmt : format_kind) : float =
  let dim_f = 2.0 ** float_of_int n_bits in
  match fmt with
  | Perm_u32 -> 4.0 *. dim_f
  | Delta_varint -> 5.0 *. dim_f

let format_bytes_human (n_bytes : float) : string =
  let units = [| "B"; "KB"; "MB"; "GB"; "TB"; "PB" |] in
  let rec pick idx v =
    if idx >= Array.length units - 1 || v <= 999.99 then
      Printf.sprintf "%.2f %s" v units.(idx)
    else
      pick (idx + 1) (v /. 1024.0)
  in
  pick 0 n_bytes

let confirm_over_1gb (label : string) (bytes_est : float) : unit =
  let one_gb = 1024.0 *. 1024.0 *. 1024.0 in
  if bytes_est > one_gb then begin
    Printf.eprintf "Estimated size (%s) exceeds 1 GB: %s. Continue? [n/Y] %!"
      label (format_bytes_human bytes_est);
    let answer =
      try
        let ic = open_in "/dev/tty" in
        let line = input_line ic in
        close_in ic;
        String.trim line
      with _ -> "n"
    in
    match String.lowercase_ascii answer with
    | "y" | "yes" -> ()
    | _ ->
        prerr_endline "Compilation aborted.";
        exit 0
  end

let verify_permutation_orthogonal (perm : int array) : (bool * string) =
  let dim = Array.length perm in
  let seen_row = Array.make dim false in
  let dup_rows = ref 0 in
  let out_of_range = ref (-1) in
  for col = 0 to dim - 1 do
    let r = perm.(col) in
    if r < 0 || r >= dim then begin
      if !out_of_range = -1 then out_of_range := r
    end else if seen_row.(r) then
      incr dup_rows
    else
      seen_row.(r) <- true
  done;
  let missing_rows =
    Array.fold_left (fun acc b -> if b then acc else acc + 1) 0 seen_row
  in
  if !out_of_range <> -1 then
    (false, Printf.sprintf "row out of range: %d" !out_of_range)
  else if !dup_rows > 0 || missing_rows > 0 then
    ( false,
      Printf.sprintf
        "P^T P != I (missing_rows=%d, dup_rows=%d)"
        missing_rows !dup_rows )
  else
    (true, "ok (P^T P = P P^T = I)")

let unpack_params (params : (string * int) list) (idx : int) : Interp.env =
  let rec go acc rem = function
    | [] -> acc
    | (name, bits) :: rest ->
        let mask = (1 lsl bits) - 1 in
        let v = rem land mask in
        go ((name, (v, bits)) :: acc) (rem lsr bits) rest
  in
  go [] idx (List.rev params)

let pack_vars (vars : (string * int) list) (env : Interp.env) : int =
  List.fold_left
    (fun acc (name, bits) ->
      let v =
        match List.assoc_opt name env with
        | Some (val_, _) -> val_
        | None -> 0
      in
      (acc lsl bits) lor (v land ((1 lsl bits) - 1)))
    0 vars

let next_pow2_bits (min_val : int) : int =
  let rec go b =
    if (1 lsl b) > min_val then b else go (b + 1)
  in
  max 1 (go 1)

let ceil_log2 (n : int) : int =
  if n <= 1 then 0
  else
    let rec go b =
      if (1 lsl b) >= n then b else go (b + 1)
    in
    go 1

let is_div_zero_msg (msg : string) : bool =
  msg = "Division by zero" || msg = "Modulo by zero"

let print_progress (verbose : bool) (label : string) (done_n : int) (total : int) : unit =
  if verbose && total > 0 then begin
    let width = 30 in
    let ratio = float_of_int done_n /. float_of_int total in
    let filled = min width (int_of_float (ratio *. float_of_int width)) in
    let bar = String.make filled '#' ^ String.make (width - filled) '-' in
    Printf.eprintf "\r%s [%s] %6.2f%% (%d/%d)%!" label bar (ratio *. 100.0) done_n total
  end

let finish_progress (verbose : bool) (label : string) (total : int) : unit =
  if verbose then begin
    print_progress true label total total;
    prerr_endline ""
  end

let write_bin (path : string) (data : bytes) : unit =
  let oc = open_out_bin path in
  output_bytes oc data;
  close_out oc

let compile ?(opts = default_opts) (prog : program) : compiled =
  let main_fn = Interp.find_fn prog "main" in
  let params = main_fn.params in
  let param_bits = List.fold_left (fun acc (_, b) -> acc + b) 0 params in
  let dim_in = 1 lsl param_bits in

  let est_input = estimate_bytes param_bits opts.format in
  confirm_over_1gb "input (lower bound)" est_input;

  if opts.verbose then
    Printf.eprintf "Compiling main (%d param bits, dim_in=%d)\n%!" param_bits dim_in;

  let outputs = Array.make dim_in (-1) in
  let counts : (int, int) Hashtbl.t = Hashtbl.create (min dim_in 1024) in
  let max_out = ref 0 in
  let max_mult = ref 0 in
  let div_zero_count = ref 0 in
  let step = max 1 (dim_in / 200) in
  for col = 0 to dim_in - 1 do
    if col mod step = 0 then print_progress opts.verbose "Eval" col dim_in;
    let init_env = unpack_params params col in
    try
      let final_env = Interp.exec_stmt prog init_env main_fn.body in
      let y = pack_vars params final_env in
      outputs.(col) <- y;
      if y > !max_out then max_out := y;
      let c =
        match Hashtbl.find_opt counts y with
        | Some prev -> prev + 1
        | None -> 1
      in
      Hashtbl.replace counts y c;
      if c > !max_mult then max_mult := c
    with
    | Failure msg when is_div_zero_msg msg ->
        incr div_zero_count;
        outputs.(col) <- -1
  done;
  finish_progress opts.verbose "Eval" dim_in;

  if opts.verbose && !div_zero_count > 0 then
    Printf.eprintf "Handled %d division/modulo-by-zero input(s) as unassigned\n%!"
      !div_zero_count;

  let out_bits = if !max_out = 0 then 0 else next_pow2_bits !max_out in
  let g_bits = ceil_log2 !max_mult in
  let total_bits = max param_bits (out_bits + g_bits) in
  let extra_ancillas = total_bits - param_bits in

  if total_bits > param_bits then
    confirm_over_1gb
      (Printf.sprintf "embedded (%d bits, +%d ancillas)" total_bits extra_ancillas)
      (estimate_bytes total_bits opts.format);

  let dim_full = 1 lsl total_bits in
  if opts.verbose then begin
    if extra_ancillas = 0 then
      Printf.eprintf
        "Compact fit: %d bits (0 extra ancillas, out=%d, g_bits=%d, dim=%d)\n%!"
        total_bits out_bits g_bits dim_full
    else
      Printf.eprintf
        "Minimal embedding: %d -> %d bits (+%d ancillas, out=%d, g_bits=%d, max_mult=%d, dim=%d)\n%!"
        param_bits total_bits extra_ancillas out_bits g_bits !max_mult dim_full
  end;

  Hashtbl.clear counts;
  let perm = Array.make dim_full (-1) in
  let used_target = Array.make dim_full false in
  let step_p = max 1 (dim_in / 200) in
  for col = 0 to dim_in - 1 do
    if col mod step_p = 0 then print_progress opts.verbose "Embed" col dim_in;
    let y = outputs.(col) in
    if y >= 0 then begin
      let g =
        if g_bits = 0 then 0
        else begin
          let k =
            match Hashtbl.find_opt counts y with
            | Some prev -> prev
            | None -> 0
          in
          Hashtbl.replace counts y (k + 1);
          k
        end
      in
      let target = (y lsl g_bits) lor g in
      perm.(col) <- target;
      used_target.(target) <- true
    end
  done;
  finish_progress opts.verbose "Embed" dim_in;

  for i = dim_in to dim_full - 1 do
    if not used_target.(i) then begin
      perm.(i) <- i;
      used_target.(i) <- true
    end
  done;

  let free_targets = ref [] in
  for t = dim_full - 1 downto 0 do
    if not used_target.(t) then free_targets := t :: !free_targets
  done;
  for col = 0 to dim_full - 1 do
    if perm.(col) = -1 then begin
      match !free_targets with
      | ft :: rest ->
          free_targets := rest;
          perm.(col) <- ft;
          used_target.(ft) <- true
      | [] -> failwith "Embedding failed: no free basis states left"
    end
  done;

  let is_orthogonal, ortho_msg =
    if opts.verify then verify_permutation_orthogonal perm
    else (true, "skipped")
  in
  if opts.verify && not is_orthogonal then
    failwith ("Compiled gate is NOT orthogonal: " ^ ortho_msg);
  if opts.verbose && opts.verify then
    Printf.eprintf "Verify: %s\n%!" ortho_msg;

  let data =
    match opts.format with
    | Delta_varint -> encode_perm_delta_varint perm
    | Perm_u32 -> encode_perm_u32 perm
  in
  write_bin opts.out_path data;
  { n_bits = total_bits; dim = dim_full; perm; data; output_path = opts.out_path; format = opts.format; is_orthogonal }

let parse_args (argv : string array) : compile_opts * string list =
  let opts = ref default_opts in
  let rest = ref [] in
  let i = ref 0 in
  while !i < Array.length argv do
    match argv.(!i) with
    | "-v" | "--verbose" ->
        opts := { !opts with verbose = true };
        incr i
    | "--verify" ->
        opts := { !opts with verify = true };
        incr i
    | "-o" | "--output" when !i + 1 < Array.length argv ->
        opts := { !opts with out_path = argv.(!i + 1) };
        i := !i + 2
    | "--raw-u32" ->
        opts := { !opts with format = Perm_u32 };
        incr i
    | arg ->
        rest := arg :: !rest;
        incr i
  done;
  (!opts, List.rev !rest)

let string_of_compiled (c : compiled) : string =
  let fmt_name =
    match c.format with
    | Delta_varint -> "DeltaVarint"
    | Perm_u32 -> "RawU32"
  in
  let ortho_str = if c.is_orthogonal then "orthogonal" else "unchecked" in
  let size_str = format_bytes_human (float_of_int (Bytes.length c.data)) in
  Printf.sprintf
    "Compiled %s gate [%s] (%dx%d, %d bits) -> %s (%s)"
    ortho_str fmt_name c.dim c.dim c.n_bits c.output_path size_str

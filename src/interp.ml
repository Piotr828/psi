open Ast

type trace =
  | Leaf of int
  | Bin of op * int * trace * trace

and op = Sum | Prod | Dif | Quo

type res = {
  value : int;
  history : trace;
}

let binop oper a b =
  let va = a.value in
  let vb = b.value in
  let value, inv_key =
    match oper with
    | Sum  -> (va + vb, vb)
    | Dif  -> (va - vb, vb)
    | Prod -> (va * vb, vb)
    | Quo  ->
        if vb = 0 then failwith "Division by zero"
        else (va / vb, vb)
  in
  {
    value;
    history = Bin (oper, inv_key, a.history, b.history);
  }

let rec eval = function
  | Int n ->
      { value = n; history = Leaf n }
  | Add (a, b) ->
      let ra = eval a in
      let rb = eval b in
      binop Sum ra rb
  | Sub (a, b) ->
      let ra = eval a in
      let rb = eval b in
      binop Dif ra rb
  | Mul (a, b) ->
      let ra = eval a in
      let rb = eval b in
      binop Prod ra rb
  | Div (a, b) ->
      let ra = eval a in
      let rb = eval b in
      binop Quo ra rb


let string_of_res r = string_of_int r.value


let invert _expr = failwith "not implemented"
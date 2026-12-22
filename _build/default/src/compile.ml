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

let compile _expr = failwith "to be added"
let string_of_compiled _expr = failwith "to be added"
open Ast

type mode =
  | Interp
  | Compile

let parse_string (s : string) : expr =
  let lexbuf = Lexing.from_string s in
  try Parser.main Lexer.token lexbuf with
  | Lexer.Error msg ->
      prerr_endline ("Lexer error: " ^ msg);
      exit 1
  | Parser.Error ->
      let pos = lexbuf.Lexing.lex_curr_p in
      prerr_endline
        (Printf.sprintf "Syntax error at line %d, char %d"
           pos.Lexing.pos_lnum
           (pos.Lexing.pos_cnum - pos.Lexing.pos_bol));
      exit 1

let read_input () : mode * bool * string =
  let args = Array.to_list Sys.argv |> List.tl in
  let rec go mode_acc rev_acc expr_acc = function
    | [] ->
        let src =
          match List.rev expr_acc with
          | [] ->
              let buf = Buffer.create 256 in
              (try
                 while true do
                   Buffer.add_string buf (input_line stdin);
                   Buffer.add_char buf '\n'
                 done
               with End_of_file -> ());
              Buffer.contents buf
          | xs -> String.concat " " xs
        in
        (mode_acc, rev_acc, src)
    | ("-c" | "--compile") :: rest -> go Compile rev_acc expr_acc rest
    | ("-r" | "--reverse") :: rest -> go mode_acc true expr_acc rest
    | "-e" :: expr_s :: rest -> go mode_acc rev_acc (expr_s :: expr_acc) rest
    | arg :: rest -> go mode_acc rev_acc (arg :: expr_acc) rest
  in
  go Interp false [] args

let () =
  let mode, reverse, raw_input = read_input () in
  let input = String.trim raw_input in
  if input = "" then (
    prerr_endline "Usage: psi [-c|--compile] [-r|--reverse] [-e \"expr\" | expr]";
    exit 1);
  let ast = parse_string input in
  let ast = if reverse then Interp.invert ast else ast in
  match mode with
  | Interp ->
      let res = Interp.eval ast in
      print_endline (Interp.string_of_res res)
  | Compile ->
      let out = Compile.compile ast in
      print_endline (Compile.string_of_compiled out)
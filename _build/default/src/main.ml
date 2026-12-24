open Ast

type mode =
  | Interp
  | Compile

let parse_string (s : string) : program =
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

let read_file path =
  let ic = open_in path in
  let len = in_channel_length ic in
  let s = really_input_string ic len in
  close_in ic;
  s

let read_stdin () =
  let buf = Buffer.create 256 in
  (try
     while true do
       Buffer.add_string buf (input_line stdin);
       Buffer.add_char buf '\n'
     done
   with End_of_file -> ());
  Buffer.contents buf

let read_input () : mode * bool * string * int list =
  let argv = Array.to_list Sys.argv |> List.tl in
  let rec go mode_acc rev_acc src_opt args_acc = function
    | [] ->
        let src =
          match src_opt with
          | Some s -> s
          | None -> read_stdin ()
        in
        (mode_acc, rev_acc, src, List.rev args_acc)
    | ("-c" | "--compile") :: rest -> go Compile rev_acc src_opt args_acc rest
    | ("-r" | "--reverse") :: rest -> go mode_acc true src_opt args_acc rest
    | "-e" :: code :: rest -> go mode_acc rev_acc (Some code) args_acc rest
    | "-f" :: path :: rest -> go mode_acc rev_acc (Some (read_file path)) args_acc rest
    | "--" :: rest ->
        let nums = List.map int_of_string rest in
        let src =
          match src_opt with
          | Some s -> s
          | None -> read_stdin ()
        in
        (mode_acc, rev_acc, src, List.rev_append args_acc nums)
    | arg :: rest ->
        (match int_of_string_opt arg with
         | Some n -> go mode_acc rev_acc src_opt (n :: args_acc) rest
         | None ->
             if src_opt = None && Sys.file_exists arg then
               go mode_acc rev_acc (Some (read_file arg)) args_acc rest
             else
               go mode_acc rev_acc (Some arg) args_acc rest)
  in
  go Interp false None [] argv

let () =
  let mode, reverse, raw_input, main_args = read_input () in
  let input = String.trim raw_input in
  if input = "" then (
    prerr_endline "Usage: psi [-c|--compile] [-r|--reverse] [-e \"code\" | -f file | file] [arg1 arg2 ...]";
    exit 1);
  let ast = parse_string input in
  let ast = Interp.optimize ast in
  let ast = Interp.assign_bool_vars ast in
  let ast = if reverse then Interp.invert ast else ast in
  match mode with
  | Interp ->
      let res = Interp.eval ast main_args in
      print_endline (Interp.string_of_res res)
  | Compile ->
      let out = Compile.compile ast in
      print_endline (Compile.string_of_compiled out)
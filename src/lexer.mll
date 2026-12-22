{
  open Parser
  exception Error of string
}

rule token = parse
  | [' ' '\t' '\r' '\n'] | "//" [^'\n']*  { token lexbuf }
  | ['0'-'9']+ as n                       { INT (int_of_string n) }
  | "*"                                   { MUL }
  | "/"                                   { DIV }
  | "+"                                   { PLUS }
  | "-"                                   { MINUS }
  | eof                                   { EOF }
  | _ as c                                { raise (Error ("Nieznany znak w wejściu " ^ String.make 1 c)) }
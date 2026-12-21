{
  open Parser 
}
rule token = parse
  | [' ' '\t' '\r' '\n'] | "//" [^'\n']*              { read lexbuf }
  | ['0'-'9']+ as n                                   { INT (int_of_string n) }
  | "*"                                               { MUL }                                      
  | "/"                                               { DIV }                                      
  | "+"                                               { PLUS }                                      
  | "-"                                               { MINUS }                                      
  | eof                                               { EOF }
  | _  as c                                           { failwith ("Nieznany znak w wejściu " ^ String.make 1 c) }
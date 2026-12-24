{
  open Parser
  exception Error of string
}

rule token = parse
  | [' ' '\t' '\r']                       { token lexbuf }
  | '\n'                                  { Lexing.new_line lexbuf; token lexbuf }
  | "//" [^'\n']*                         { token lexbuf }
  | ['0'-'9']+ as n                       { INT (int_of_string n) }
  | "*"                                   { MUL }
  | "/"                                   { DIV }
  | "+"                                   { PLUS }
  | "-"                                   { MINUS }
  | "def"                                 { DEF }
  | ":="                                  { COLONEQ }
  | "+="                                  { PLUSEQ }
  | "-="                                  { MINUSEQ }
  | "^="                                  { CARETEQ }
  | "^"                                   { CARET }
  | "swap"                                { SWAP }
  | ":"                                   { COLON }
  | ","                                   { COMMA }
  | ";"                                   { SEMI }
  | "("                                   { LPAREN }
  | ")"                                   { RPAREN }
  | "{"                                   { LBRACE }
  | "}"                                   { RBRACE }
  | "if"                                  { IF }
  | "else"                                { ELSE }
  | "=="                                  { EQEQ }
  | "!="                                  { NEQ }
  | "<"                                   { LT }
  | ">"                                   { GT }
  | "<="                                  { LEQ }
  | ">="                                  { GEQ }
  | "while"                               { WHILE }
  | "let"                                 { LET }
  | "=="                                  { EQEQ }
  | "!="                                  { NEQ }
  | "="                                   { EQ }
  | "%"                                   { MOD }
  | "&"                                   { AND }
  | "|"                                   { OR }
  | "["                                   { LBRACKET }
  | "]"                                   { RBRACKET }
  | "#"                                   { HASH }
  | ['a'-'z' 'A'-'Z' '_']['a'-'z' 'A'-'Z' '0'-'9' '_']* as id { IDENT id }
  | eof                                   { EOF }
  | _ as c                                { raise (Error ("Nieznany znak w wejściu " ^ String.make 1 c)) }
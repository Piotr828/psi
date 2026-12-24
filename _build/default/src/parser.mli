
(* The type of tokens. *)

type token = 
  | WHILE
  | SWAP
  | SEMI
  | RPAREN
  | RBRACKET
  | RBRACE
  | PLUSEQ
  | PLUS
  | OR
  | NOT
  | NEQ
  | MUL
  | MOD
  | MINUSEQ
  | MINUS
  | LT
  | LPAREN
  | LET
  | LEQ
  | LBRACKET
  | LBRACE
  | INT of (int)
  | IF
  | IDENT of (string)
  | HASH
  | GT
  | GEQ
  | EQEQ
  | EQ
  | EOF
  | ELSE
  | DIV
  | DEF
  | COMMA
  | COLONEQ
  | COLON
  | CARETEQ
  | CARET
  | AND

(* This exception is raised by the monolithic API functions. *)

exception Error

(* The monolithic API. *)

val main: (Lexing.lexbuf -> token) -> Lexing.lexbuf -> (Ast.program)

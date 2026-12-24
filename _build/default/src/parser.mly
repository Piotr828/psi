%{
  open Ast
%}

%token EOF
%token <int> INT
%token <string> IDENT
%token MUL DIV MOD
%token PLUS MINUS
%token LPAREN RPAREN LBRACE RBRACE
%token DEF IF ELSE WHILE LET
%token PLUSEQ MINUSEQ COLONEQ
%token CARETEQ CARET SWAP
%token COLON COMMA SEMI
%token EQEQ NEQ NOT AND OR LEQ GEQ LT GT EQ
%token LBRACKET RBRACKET HASH

%start main
%type <Ast.program> main

%%

main:
  | fs = nonempty_list(fn_def) EOF { fs }

fn_def:
  | DEF name = IDENT LPAREN ps = separated_list(COMMA, param) RPAREN LBRACE body = stmt_list RBRACE
      { { name; params = ps; body } }

param:
  | name = IDENT COLON bits = INT { (name, bits) }

stmt_list:
  | s = stmt { s }
  | s = stmt SEMI { s }
  | s1 = stmt SEMI s2 = stmt_list { Seq (s1, s2) }
  | s1 = stmt s2 = stmt_list { Seq (s1, s2) }

stmt:
  | x = IDENT PLUSEQ e = expr { AddTo (x, e) }
  | x = IDENT MINUSEQ e = expr { SubFrom (x, e) }
  | x = IDENT CARETEQ e = expr { XorWith (x, e) }
  | x = IDENT COLONEQ e = expr { XorWith (x, e) }
  | x = IDENT LBRACKET i = expr RBRACKET PLUSEQ e = expr
      { ListAddTo (x, i, e) }
  | x = IDENT LBRACKET i = expr RBRACKET MINUSEQ e = expr
      { ListSubFrom (x, i, e) }
  | x = IDENT LBRACKET i = expr RBRACKET CARETEQ e = expr
      { ListXorWith (x, i, e) }
  | x = IDENT LBRACKET i = expr RBRACKET COLONEQ e = expr
      { ListXorWith (x, i, e) }
  | x = IDENT LBRACKET i = expr RBRACKET EQ e = expr
      { ListAppend (x, i, None, e, false) }
  | x = IDENT LBRACKET i = expr RBRACKET COLON bits = INT EQ e = expr
      { ListAppend (x, i, Some bits, e, false) }
  | SWAP LPAREN a = lval COMMA b = lval RPAREN
      { match a, b with
        | LVar x, LVar y -> Swap (x, y)
        | _ -> ListSwap (a, b) }
  | IF LPAREN c = expr RPAREN LBRACE t = stmt_list RBRACE ELSE LBRACE e = stmt_list RBRACE
      { If (None, c, t, e) }
  | f = IDENT LPAREN args = separated_list(COMMA, IDENT) RPAREN { Call (f, args) }
  | c = bool_expr { StoreBool (None, c) }
  | WHILE LPAREN c = expr COMMA lim = INT RPAREN LBRACE b = stmt_list RBRACE
      { While (None, false, c, lim, b) }
  | LET x = IDENT COLON bits = INT EQ e = expr
      { Let (x, bits, e, false) }
  | LET x = IDENT EQ LBRACKET es = separated_list(COMMA, expr) RBRACKET
      { LetList (x, None, es, false) }
  | LET x = IDENT COLON bits = INT EQ LBRACKET es = separated_list(COMMA, expr) RBRACKET
      { LetList (x, Some bits, es, false) }
  | LET x = IDENT LBRACKET i = expr RBRACKET EQ e = expr
      { ListAppend (x, i, None, e, false) }
  | LET x = IDENT LBRACKET i = expr RBRACKET COLON bits = INT EQ e = expr
      { ListAppend (x, i, Some bits, e, false) }

lval:
  | x = IDENT { LVar x }
  | x = IDENT LBRACKET i = expr RBRACKET { LIndex (x, i) }
bool_expr:
  | b1 = bool_expr OR b2 = bool_and  { Or (b1, b2) }
  | b = bool_and                     { b }

bool_and:
  | b1 = bool_and AND b2 = bool_atom { And (b1, b2) }
  | b = bool_atom                    { b }

bool_atom:
  | NOT f = factor                   { Not f }
  | a = arith EQEQ b = arith         { Eq (a, b) }
  | a = arith NEQ b = arith          { Neq (a, b) }
  | a = arith LEQ b = arith          { Le (a, b) }
  | a = arith GEQ b = arith          { Ge (a, b) }
  | a = arith LT b = arith           { Lt (a, b) }
  | a = arith GT b = arith           { Gt (a, b) }

expr:
  | e1 = expr OR e2 = expr_and       { Or (e1, e2) }
  | e = expr_and                     { e }

expr_and:
  | e1 = expr_and AND e2 = cmp       { And (e1, e2) }
  | e = cmp                          { e }

cmp:
  | a = arith EQEQ b = arith         { Eq (a, b) }
  | a = arith NEQ b = arith          { Neq (a, b) }
  | a = arith LEQ b = arith          { Le (a, b) }
  | a = arith GEQ b = arith          { Ge (a, b) }
  | a = arith LT b = arith           { Lt (a, b) }
  | a = arith GT b = arith           { Gt (a, b) }
  | a = arith                        { a }

arith:
  | a = arith PLUS b = term  { Add (a, b) }
  | a = arith MINUS b = term { Sub (a, b) }
  | a = arith CARET b = term { Xor (a, b) }
  | t = term                 { t }

term:
  | a = term MUL b = factor { Mul (a, b) }
  | a = term DIV b = factor { Div (a, b) }
  | a = term MOD b = factor { Mod (a, b) }
  | f = factor              { f }

factor:
  | NOT f = factor                         { Not f }
  | LPAREN e = expr RPAREN                 { e }
  | HASH x = IDENT                         { Len x }
  | x = IDENT LBRACKET i = expr RBRACKET   { Index (x, i) }
  | x = IDENT                              { Var x }
  | i = INT                                { Int i }
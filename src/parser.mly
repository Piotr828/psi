%{
	open Ast
%}
%token EOF
%token <int> INT
%token MUL DIV
%token PLUS MINUS

%start main
%type <Ast.expr> main

%%
main:
	| e = arith EOF {e}

arith:
	| a = arith PLUS b = term {Add (a, b)}
	| a = arith MINUS b = term {Sub (a, b)}
	| t = term {t}

term:
	| a = term MUL b = factor {Mul (a, b)}
	| a = term DIV b = factor {Div (a, b)}
	| a = factor {a}

factor:
	| i = INT {Int i}
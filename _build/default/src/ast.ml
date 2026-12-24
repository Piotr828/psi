type expr =
  | Int of int
  | Var of string
  | Index of string * expr
  | Len of string
  | Not of expr
  | Add of expr * expr
  | Sub of expr * expr
  | Mul of expr * expr
  | Div of expr * expr
  | Xor of expr * expr
  | Eq  of expr * expr
  | Neq of expr * expr
  | Lt  of expr * expr
  | Gt  of expr * expr
  | Le  of expr * expr
  | Ge  of expr * expr
  | Mod of expr * expr
  | And of expr * expr
  | Or  of expr * expr


type lval =
  | LVar of string
  | LIndex of string * expr

type stmt =
  | AddTo of string * expr
  | SubFrom of string * expr
  | XorWith of string * expr
  | Swap of string * string
  | Call of string * string list
  | Seq of stmt * stmt
  | If of string option * expr * stmt * stmt
  | StoreBool of string option * expr
  | While of string option * bool * expr * int * stmt
  | Let of string * int * expr * bool
  | LetList of string * int option * expr list * bool
  | ListAppend of string * expr * int option * expr * bool
  | ListAddTo of string * expr * expr
  | ListSubFrom of string * expr * expr
  | ListXorWith of string * expr * expr
  | ListSwap of lval * lval

type param = string * int

type fn_def = {
  name : string;
  params : param list;
  body : stmt;
}

type program = fn_def list
(comment) @comment
(string) @string
(integer) @number
(boolean) @constant.builtin

["import" "pub" "fn" "struct" "enum" "impl" "for" "trait" "copy" "linear"
 "view" "mut" "out" "from" "use" "where" "once" "dyn" "return"
 "break" "continue" "if" "else" "match" "in" "while" "loop" "unsafe"] @keyword
(let_condition "let" @keyword)
"self" @variable.builtin

(function_definition name: (identifier) @function)
(call function: (path (identifier) @function.call .))
(call function: (field_expression name: (identifier) @function.method.call))
(call function: (specialization . (path (identifier) @function.call .)))
(call function: (specialization . (field_expression name: (identifier) @function.method.call)))
(struct_definition name: (identifier) @type)
(enum_definition name: (identifier) @type)
(trait_definition (identifier) @type)
(type_name (path (identifier) @type))
(variant (identifier) @constructor)
(field_expression name: (identifier) @property)
(record (path (identifier) @type))
(field_initializer name: (identifier) @property)
(struct_definition (constraint (identifier) @property))

["=" ":=" "->" "+" "-" "*" "/" "%" "+%" "-%" "*%" "+|" "-|" "==" "!=" "<"
 "<=" ">" ">=" "&&" "||" "&" "|" "^" "<<" ">>" "!" "?" ".." "+=" "-=" "*="
 "/=" "%=" "&=" "|=" "^=" "<<=" ">>="] @operator

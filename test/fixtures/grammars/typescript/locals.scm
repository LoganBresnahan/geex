;; https://github.com/tree-sitter/tree-sitter-typescript @ v0.23.2 (f975a621f4e7), queries/locals.scm
(required_parameter (identifier) @local.definition)
(optional_parameter (identifier) @local.definition)

;; https://github.com/tree-sitter/tree-sitter-javascript @ v0.25.0 (44c892e0be05), queries/locals.scm
; Scopes
;-------

[
  (statement_block)
  (function_expression)
  (arrow_function)
  (function_declaration)
  (method_definition)
] @local.scope

; Definitions
;------------

(pattern/identifier) @local.definition

(variable_declarator
  name: (identifier) @local.definition)

; References
;------------

(identifier) @local.reference

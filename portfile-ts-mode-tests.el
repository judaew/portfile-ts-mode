;;; portfile-ts-mode-tests.el --- Tests for portfile-ts-mode -*- lexical-binding: t; -*-

;; Copyright (C) 2026
;;
;; Author: Vadym-Valdis Yudaiev <judaew@outlook.com>
;; URL: https://github.com/judaew/portfile-ts-mode
;; SPDX-License-Identifier: MIT
;; Package-Requires: ((emacs "30.1"))
;; Keywords: languages, macports, portfile

;;; Commentary:
;;
;; ERT tests for `portfile-ts-mode'.
;;
;; The tests need the `portfile' tree-sitter grammar.  They use a locally
;; built grammar when one is available, either through the environment
;; variable `PORTFILE_TS_TREE_SITTER_DIR' or through the conventional
;; sibling checkout at ../tree-sitter-portfile/build.  Otherwise the
;; grammar installed for Emacs is used.
;;
;; Run with:
;;
;;   emacs --batch -Q -L . -l portfile-ts-mode-tests.el \
;;         -f ert-run-tests-batch-and-exit

;;; Code:

(require 'ert)
(require 'portfile-ts-mode)

(defvar portfile-ts-mode-tests-grammar-dir
  (or (getenv "PORTFILE_TS_TREE_SITTER_DIR")
      (expand-file-name
       "../tree-sitter-portfile/build"
       (file-name-directory
        (or load-file-name buffer-file-name default-directory))))
  "Directory containing a locally built portfile grammar.")

(when (and portfile-ts-mode-tests-grammar-dir
           (file-directory-p portfile-ts-mode-tests-grammar-dir))
  (add-to-list 'treesit-extra-load-path portfile-ts-mode-tests-grammar-dir))

(defun portfile-ts-mode-tests--cap (query)
  "Return the number of captures for QUERY in the current buffer."
  (length (treesit-query-capture treesit-primary-parser query)))

(defun portfile-ts-mode-tests--face-at (pos)
  "Return face at POS."
  (get-text-property pos 'face))

(defun portfile-ts-mode-tests--search (needle)
  "Move point to start of NEEDLE and return point."
  (goto-char (point-min))
  (search-forward needle)
  (- (point) (length needle)))

(defmacro portfile-ts-mode-tests--with-portfile (content &rest body)
  "Insert CONTENT in a Portfile buffer and evaluate BODY in it."
  (declare (indent 1) (debug t))
  `(with-temp-buffer
     (insert ,content)
     (portfile-ts-mode)
     (unless treesit-primary-parser
       (error "portfile-ts-mode did not create a parser; is the grammar installed?"))
     ,@body))

;;; Queries

(ert-deftest portfile-ts-mode-test-modified-queries-compile ()
  "Queries changed for the new grammar compile and match current `dev'."
  (dolist (query '(((raw_braced_word) @font-lock-string-face)
                   ((reinplace_command "reinplace" @font-lock-builtin-face))
                   ((livecheck_regex_command "livecheck.regex" @font-lock-property-name-face))))
    (should (treesit-query-compile 'portfile query))))

;;; Node shapes

(ert-deftest portfile-ts-mode-test-proc-body-is-braced-script ()
  "A proc body is a braced_script containing commands."
  (portfile-ts-mode-tests--with-portfile "proc p {} {\na\n}\n"
    ;; The parameters are still an ordinary braced_word.
    (should (= 1 (portfile-ts-mode-tests--cap
                  '((proc_command parameters: (braced_word) @parameters)))))
    ;; The body is a braced_script with a nested command.
    (should (= 1 (portfile-ts-mode-tests--cap
                  '((proc_command body: (braced_script) @body)))))
    (should (= 1 (portfile-ts-mode-tests--cap
                  '((proc_command body: (braced_script (command) @inner))))))
    (indent-region (point-min) (point-max))
    (should (equal (buffer-string) "proc p {} {\n    a\n}\n"))))

(ert-deftest portfile-ts-mode-test-reinplace-command ()
  "A reinplace command has its own node and raw braced arguments."
  (portfile-ts-mode-tests--with-portfile
      "reinplace {s|[[:space:]]+| |} ${file}\n"
    (should (= 1 (portfile-ts-mode-tests--cap
                  '((reinplace_command "reinplace" @name)))))
    (should (equal (treesit-node-text
                    (cdr (assq 'name
                               (treesit-query-capture
                                treesit-primary-parser
                                '((reinplace_command "reinplace" @name))))))
                   "reinplace"))
    (should (= 1 (portfile-ts-mode-tests--cap
                  '((raw_braced_word) @arg))))
    ;; reinplace is no longer a generic command with a word_list.
    (should (= 0 (portfile-ts-mode-tests--cap
                  '((command name: (simple_word) @name)))))
    (font-lock-ensure)
    (should (eq (get-text-property (point-min) 'face)
                'font-lock-builtin-face))
    (should (eq (get-text-property
                 (+ (point-min) (length "reinplace ")) 'face)
                'font-lock-string-face))))

(ert-deftest portfile-ts-mode-test-livecheck-regex-command ()
  "A livecheck.regex command has its own node and raw braced regexps."
  (portfile-ts-mode-tests--with-portfile
      (concat "livecheck.regex {([^\"]+)}\n"
              "livecheck.regex {[[:space:]]+}\n"
              "livecheck.regex {[0-9.]+}\n"
              "livecheck.regex foo\n")
    (should (= 4 (portfile-ts-mode-tests--cap
                  '((livecheck_regex_command "livecheck.regex" @name)))))
    (should (= 3 (portfile-ts-mode-tests--cap
                  '((raw_braced_word) @regex))))
    ;; livecheck.regex is no longer a generic command with a word_list.
    (should (= 0 (portfile-ts-mode-tests--cap
                  '((command name: (simple_word) @name)))))
    (font-lock-ensure)
    (should (eq (get-text-property (point-min) 'face)
                'font-lock-property-name-face))
    ;; Ordinary words are not highlighted as raw braced strings.
    (goto-char (point-min))
    (search-forward "foo")
    (should-not (eq (get-text-property (1- (point)) 'face)
                    'font-lock-string-face))))

;;; Indentation

(ert-deftest portfile-ts-mode-test-indent-continuation ()
  "Continuation lines and existing commands keep their indentation."
  (portfile-ts-mode-tests--with-portfile
      (concat "checksums rmd160 abc \\\n"
              "sha256 def\n"
              "post-patch {\n"
              "reinplace \"s|a|b|g\" \\\n"
              "${worksrcpath}/foo\n"
              "xinstall -m 755 ${worksrcpath}/foo \\\n"
              "${destroot}${prefix}/bin/foo\n"
              "}\n"
              "if {${x}} {\n"
              "depends_lib-append port:zlib \\\n"
              "port:bzip2\n"
              "long_description \\\n"
              "    hello\n"
              "}\n")
    (indent-region (point-min) (point-max))
    (should (equal
             (buffer-string)
             (concat "checksums rmd160 abc \\\n"
                     "                    sha256 def\n"
                     "post-patch {\n"
                     "    reinplace \"s|a|b|g\" \\\n"
                     "        ${worksrcpath}/foo\n"
                     "    xinstall -m 755 ${worksrcpath}/foo \\\n"
                     "        ${destroot}${prefix}/bin/foo\n"
                     "}\n"
                     "if {${x}} {\n"
                     "    depends_lib-append port:zlib \\\n"
                     "                    port:bzip2\n"
                     "    long_description \\\n"
                     "        hello\n"
                     "}\n")))))

;;; Control structures

(ert-deftest portfile-ts-mode-test-control-structures ()
  "Control structures still parse into their dedicated nodes."
  (dolist (case '(("if {${x}} { a } elseif {${y}} then { b } else { c }\n"
                   if_command)
                  ("if {${x}} then { a } else { b }\n"
                   if_command)
                  ("foreach x {a b} {\nputs $x\n}\n"
                   foreach_command)
                  ("while {${x}} {\na\n}\n"
                   while_command)
                  ("for {set i 0} {${i} < 3} {incr i} {\na\n}\n"
                   for_command)
                  ("switch -matchvar m -indexvar i -glob -- ${x} {\na* { b }\ndefault { c }\n}\n"
                   switch_command)
                  ("variant foo description \"x\" conflicts {a b} {\nbody\n}\n"
                   variant_command)
                  ("platform darwin 23 {\nbody\n}\n"
                   platform_command)
                  ("subport foo {\nbody\n}\n"
                   subport_command)
                  ("post-destroot {\nbody\n}\n"
                   phase_hook)))
    (portfile-ts-mode-tests--with-portfile (car case)
      (let ((node-type (cadr case)))
        (should (= 1 (portfile-ts-mode-tests--cap
                      `((,node-type) @node))))))))

(ert-deftest portfile-ts-mode-test-control-keywords ()
  "Control-structure keywords still receive keyword highlighting."
  (portfile-ts-mode-tests--with-portfile
      (concat "if {${x}} { a } elseif {${y}} then { b } else { c }\n"
              "foreach x {a b} {\nputs $x\n}\n")
    (font-lock-ensure)
    (should (eq (get-text-property (point-min) 'face)
                'font-lock-keyword-face))
    (goto-char (point-min))
    (search-forward "elseif")
    (should (eq (get-text-property (1- (point)) 'face)
                'font-lock-keyword-face))))

(ert-deftest portfile-ts-mode-test-control-then-keyword ()
  "Optional `then' in `if' and `elseif' receives keyword highlighting."
  (portfile-ts-mode-tests--with-portfile
      "if {${x}} then { a } elseif {${y}} then { b } else { c }\n"
    (font-lock-ensure)
    (let ((pos (portfile-ts-mode-tests--search "then")))
      (should (eq (portfile-ts-mode-tests--face-at pos) 'font-lock-keyword-face)))
    (let ((pos (portfile-ts-mode-tests--search "then")))
      (should (eq (portfile-ts-mode-tests--face-at pos) 'font-lock-keyword-face)))))

(ert-deftest portfile-ts-mode-test-negated-word-operator ()
  "Leading `!' in `negated_word' receives operator highlighting."
  (dolist (sample '("if !$x { a }\n"
                    "if ![variant_isset docs] { a }\n"
                    "if !{$result} { a }\n"
                    "if ![string match a $y] { a }\n"))
    (portfile-ts-mode-tests--with-portfile sample
      (font-lock-ensure)
      (let ((pos (portfile-ts-mode-tests--search "!")))
        (should (eq (portfile-ts-mode-tests--face-at pos)
                    'font-lock-operator-face))))))

(ert-deftest portfile-ts-mode-test-no-argument-commands ()
  "Commands do not require `arguments: (word_list)' for name highlighting."
  (dolist (case '(("foo" . font-lock-function-call-face)
                  ("readdir" . font-lock-builtin-face)
                  ("xinstall" . font-lock-builtin-face)
                  ("file" . font-lock-builtin-face)
                  ("copy" . font-lock-builtin-face)))
    (portfile-ts-mode-tests--with-portfile (concat (car case) "\n")
      (font-lock-ensure)
      (let ((pos (portfile-ts-mode-tests--search (car case))))
        (should (eq (portfile-ts-mode-tests--face-at pos) (cdr case))))
      (should (portfile-ts-mode-tests--cap '((command name: (simple_word) @name))))
      (should (= 0 (portfile-ts-mode-tests--cap
                    '((command name: (simple_word) @name arguments: (word_list)))))))))

(ert-deftest portfile-ts-mode-test-switch-all-current-elements ()
  "Highlight current `switch' options, fields, and non-braced `switch_pair'."
  (portfile-ts-mode-tests--with-portfile
      "switch -exact -glob -regexp -nocase -matchvar m -indexvar i -- x a {b}\n"
    (let ((root (treesit-parser-root-node treesit-primary-parser)))
      (dolist (token '("--" "-exact" "-glob" "-regexp" "-nocase"
                       "-matchvar" "-indexvar"))
        (should (treesit-query-capture root `((switch_command ,token @x)))))
      (should (treesit-query-capture root '((switch_command name: "switch" @x))))
      (should (treesit-query-capture root '((switch_command subject: (_) @x))))
      (should (treesit-query-capture root '((switch_command matchvar: (_) @x))))
      (should (treesit-query-capture root '((switch_command indexvar: (_) @x))))
      (should (treesit-query-capture root '((switch_pair pattern: (_) @x))))
      (should (treesit-query-capture root '((switch_pair body: (_) @x))))))
  (portfile-ts-mode-tests--with-portfile
      "switch -glob -matchvar m -indexvar i -- ${x} {\na* { puts a }\n}\n"
    ;; Braced switch body is `body: braced_word', not `repeat1(switch_pair)'.
    (should (portfile-ts-mode-tests--cap '((switch_command body: (braced_word)))))
    (should (= 0 (portfile-ts-mode-tests--cap '((switch_pair)))))))

(ert-deftest portfile-ts-mode-test-word-shapes ()
  "Expand `_word' pointwise; `_word_simple' and `_variant_word' are separate."
  (dolist (word '("x" "\"x\"" "{x}" "[x]" "$x" "\\x" "!$x" "{*}x"))
    (portfile-ts-mode-tests--with-portfile (concat word " a\n")
      (should (treesit-query-capture
               (treesit-parser-root-node treesit-primary-parser)
               `((command name: ,portfile-ts--word-patterns @x))))))
  ;; `_concat_word' contributes components, not a `_concat_word' node.
  (portfile-ts-mode-tests--with-portfile "x$y a\n"
    (let ((root (treesit-parser-root-node treesit-primary-parser)))
      (should (treesit-query-capture
               root
               '((command name: (simple_word) @x
                          name: (variable_substitution) @y)))))))

(ert-deftest portfile-ts-mode-test-named-definition-word-shapes ()
  "`proc', `variant', `subport', and PortGroup names accept `_word' shapes."
  (let ((shapes '("x" "{x}" "\"x\"" "$x" "[x]" "\\x")))
    (dolist (word shapes)
      (portfile-ts-mode-tests--with-portfile (concat "proc " word " {} {}\n")
        (should (treesit-query-capture
                 (treesit-parser-root-node treesit-primary-parser)
                 `((proc_command proc_name: ,portfile-ts--word-patterns @x)))))
      (portfile-ts-mode-tests--with-portfile (concat "variant " word " {}\n")
        (should (treesit-query-capture
                 (treesit-parser-root-node treesit-primary-parser)
                 `((variant_command variant: ,portfile-ts--word-patterns @x)))))
      (portfile-ts-mode-tests--with-portfile (concat "subport " word " {}\n")
        (should (treesit-query-capture
                 (treesit-parser-root-node treesit-primary-parser)
                 `((subport_command subport: ,portfile-ts--word-patterns @x)))))
      (portfile-ts-mode-tests--with-portfile (concat "PortGroup " word " 1.0\n")
        (should (treesit-query-capture
                 (treesit-parser-root-node treesit-primary-parser)
                 `((portgroup_command group: ,portfile-ts--word-patterns @x))))))))

(ert-deftest portfile-ts-mode-test-word-simple-and-variant-word-shapes ()
  "Keep `_word_simple' and `_variant_word' separate from `_word'."
  (portfile-ts-mode-tests--with-portfile
      "switch -matchvar {m} -indexvar m$n -- x a {b}\n"
    (let ((root (treesit-parser-root-node treesit-primary-parser)))
      (should (treesit-query-capture root '((switch_command matchvar: (braced_word_simple) @x))))
      (should (treesit-query-capture root '((switch_command indexvar: (simple_word) @x))))))
  (portfile-ts-mode-tests--with-portfile "variant x requires m$n {}\n"
    (should (portfile-ts-mode-tests--cap '((variant_command requires: (simple_word) @x))))
    (should (portfile-ts-mode-tests--cap '((variant_command requires: (variable_substitution) @x))))))

(ert-deftest portfile-ts-mode-test-quoted-dollar-command-shape ()
  "`_quoted_dollar_command' injects `$[', `command', `]' in `quoted_word'."
  (portfile-ts-mode-tests--with-portfile "x \"$[a]$\"\n"
    (let ((root (treesit-parser-root-node treesit-primary-parser)))
      (should (treesit-query-capture root '((quoted_word "$[" @x))))
      (should (treesit-query-capture root '((quoted_word "]" @x))))
      (should (treesit-query-capture root '((quoted_word) @x)))
      (should (treesit-query-capture root '((command name: (simple_word) @x))))
      ;; `_quoted_dollar_command', `_quoted_dollar_end', `_quoted_word_content'
      ;; are hidden; `command_substitution' is a different node.
      (should-not (treesit-query-capture root '((command_substitution) @x))))))

(ert-deftest portfile-ts-mode-test-no-font-lock-rules-mismatch ()
  "All query node types/fields match current `tree-sitter-portfile@dev'."
  (let (warnings disabled)
    (cl-letf (((symbol-function 'display-warning)
               (lambda (type &rest _) (push type warnings))))
      (let ((treesit-font-lock-level 4))
        (portfile-ts-mode-tests--with-portfile ""
          (setq disabled
                (cl-loop for setting in treesit-font-lock-settings
                         unless (treesit-font-lock-setting-enable setting)
                         collect (treesit-font-lock-setting-feature setting))))))
    (should-not (memq 'treesit-font-lock-rules-mismatch warnings))
    (should-not disabled)))

(ert-deftest portfile-ts-mode-test-comments-escaped-newline-lf-crlf ()
  "Tree-sitter comment + `forward-comment' cover escaped LF and CRLF."
  (dolist (eol '("\n" "\r\n"))
    (let ((sample (concat "# foo \\" eol "bar" eol "baz" eol)))
      (portfile-ts-mode-tests--with-portfile sample
        (font-lock-ensure)
        (let ((bar-start (portfile-ts-mode-tests--search "bar"))
              (bar-end (point))
              (baz-start (portfile-ts-mode-tests--search "baz")))
          (should (eq (get-text-property bar-start 'face) 'font-lock-comment-face))
          (should-not (eq (get-text-property baz-start 'face) 'font-lock-comment-face))
          (should (portfile-ts-mode-tests--cap '((comment) @comment)))
          (goto-char (point-min))
          (should (forward-comment 1))
          (let ((result (point)))
            (should (>= result bar-end))
            (should (< result baz-start))
            (should-not (= result bar-start))))))))

(ert-deftest portfile-ts-mode-test-error-and-missing ()
  "Both synthetic `ERROR' and `MISSING' are queried for warning face."
  (portfile-ts-mode-tests--with-portfile "if {x} {\n"
    (let ((root (treesit-parser-root-node treesit-primary-parser)))
      (should (treesit-query-capture root '((MISSING) @m)))
      (should (treesit-query-capture root '((MISSING "}") @m)))
      (should-not (treesit-query-capture root '((ERROR) @e))))
    (should (treesit-query-compile
             'portfile
             '((ERROR) @font-lock-warning-face
               (MISSING) @font-lock-warning-face)))))

(ert-deftest portfile-ts-mode-test-missing-visible ()
  "Zero-width `MISSING' still marks an existing warning character."
  (dolist (sample '("x {x\n" "if {x} {\n" "proc p {} {\n"
                    "x \"\n" "x [a\n"))
    (portfile-ts-mode-tests--with-portfile sample
      (font-lock-ensure)
      (let ((root (treesit-parser-root-node treesit-primary-parser)))
        (when (treesit-query-capture root '((MISSING) @m))
          (let ((i (point-min)) found)
            (while (and (< i (point-max)) (not found))
              (setq found (eq (get-text-property i 'face)
                              'font-lock-warning-face))
              (setq i (1+ i)))
            (should found)))))))

(ert-deftest portfile-ts-mode-test-missing-forms ()
  "Check actual synthetic `ERROR' / `MISSING' per incomplete form."
  (dolist (sample '("if {x} {\n" "proc p {} {\n" "variant x {\n"
                    "subport x {\n" "x {x\n" "x \"\n" "x [a\n"))
    (portfile-ts-mode-tests--with-portfile sample
      (let ((root (treesit-parser-root-node treesit-primary-parser)))
        (should (or (treesit-query-capture root '((ERROR) @e))
                    (treesit-query-capture root '((MISSING) @m))))))))

(ert-deftest portfile-ts-mode-test-imenu ()
  "Connect `treesit-simple-imenu' with correct Portfile name fields."
  (require 'imenu)
  (portfile-ts-mode-tests--with-portfile
      (concat "proc p {} {}\n" "variant x {}\n" "subport y {}\n"
              "post-destroot {}\n" "platform darwin i386 x86_64 {}\n"
              "PortGroup python 1.0\n")
    (should (eq imenu-create-index-function #'treesit-simple-imenu))
    (let ((index (funcall imenu-create-index-function)))
      (should (assoc "p" (cdr (assoc "Functions" index))))
      (should (assoc "x" (cdr (assoc "Variants" index))))
      (should (assoc "y" (cdr (assoc "Subports" index))))
      (should (assoc "post-destroot" (cdr (assoc "Phases" index))))
      (should (assoc "darwin i386 x86_64" (cdr (assoc "Platforms" index))))
      (should (assoc "python" (cdr (assoc "PortGroups" index)))))))

(ert-deftest portfile-ts-mode-test-imenu-concatenated-definition-names ()
  "Imenu uses complete names made from adjacent word components."
  (require 'imenu)
  (portfile-ts-mode-tests--with-portfile
      (concat "subport ${name}-devel {}\n"
              "subport git-devel {}\n"
              "proc ${name}-helper {} {}\n"
              "variant ${name}-devel {}\n")
    (let ((index (funcall imenu-create-index-function)))
      (let ((subports (cdr (assoc "Subports" index))))
        (should (assoc "${name}-devel" subports))
        (should (assoc "git-devel" subports)))
      (should (assoc "${name}-helper"
                     (cdr (assoc "Functions" index))))
      (should (assoc "${name}-devel"
                     (cdr (assoc "Variants" index)))))))

(ert-deftest portfile-ts-mode-test-indent-region-first-line-and-continuation ()
  "`indent-region' aligns first-line args and preserves continuation lines."
  (let ((cases '(("name foo\n" . "name                foo\n")
                 ("name    foo\n" . "name                foo\n")
                 ("name foo bar\n" . "name                foo bar\n"))))
    (dolist (case cases)
      (portfile-ts-mode-tests--with-portfile (car case)
        (indent-region (point-min) (point-max))
        (should (equal (buffer-string) (cdr case))))))
  (portfile-ts-mode-tests--with-portfile "name foo # comment\n"
    (indent-region (point-min) (point-max))
    (should (equal (buffer-string) "name                foo # comment\n")))
  (portfile-ts-mode-tests--with-portfile "# name foo\nname[foo]\nname\n"
    (indent-region (point-min) (point-max))
    (should (equal (buffer-string) "# name foo\nname[foo]\nname\n")))
  (portfile-ts-mode-tests--with-portfile
      (concat "if {${x}} then {\na\n}\n" "proc p {} {\na\n}\n"
              "switch x a {\n    b\n}\n" "variant x {}\n" "subport x {}\n"
              "platform darwin {}\n")
    (indent-region (point-min) (point-max))
    (should (string-match-p "if {${x}} then {\n    a\n}" (buffer-string)))
    (should (string-match-p "proc p {} {\n    a\n}" (buffer-string)))
    (should (string-match-p "switch x a {\n    b\n}" (buffer-string)))))

(ert-deftest portfile-ts-mode-test-comments-backward-escaped ()
  "Backward `forward-comment' crosses escaped LF/CRLF comments."
  (dolist (eol '("\n" "\r\n"))
    (let ((sample (concat "# foo \\" eol "bar" eol "baz" eol)))
      (portfile-ts-mode-tests--with-portfile sample
        (goto-char (point-min))
        (search-forward "baz")
        (beginning-of-line)
        (should (forward-comment -1))
        (should (= (point) (point-min)))
        ;; At the start of the comment there is nothing before it:
        ;; failure restores point instead of moving.
        (should-not (forward-comment -1))
        (should (= (point) (point-min)))))))

(ert-deftest portfile-ts-mode-test-comments-forward-multiple ()
  "`forward-comment' with COUNT > 1 skips that many comments."
  (portfile-ts-mode-tests--with-portfile "# a\n# b\nx\n"
    (goto-char (point-min))
    (should (forward-comment 2))
    ;; Point lands at the end of the second comment node, i.e.
    ;; just before its terminating newline.
    (should (looking-at "\nx"))
    (should-not (forward-comment 1))
    (should (looking-at "\nx"))))

(ert-deftest portfile-ts-mode-test-completion-at-point ()
  "Completion bounds cover the word at point; candidates include options."
  (portfile-ts-mode-tests--with-portfile "vers"
    (goto-char (point-max))
    (let* ((result (portfile-ts-completion-at-point))
           (start (nth 0 result))
           (end (nth 1 result))
           (candidates (nth 2 result)))
      (should (= start (point-min)))
      (should (= end (point-max)))
      (should (member "version" candidates))
      (should (member "version-append" candidates))
      (should (member "depends_lib-append" candidates))
      (should (member "post-destroot" candidates))
      (should (eq (plist-get (nthcdr 3 result) :exclusive) 'no))))
  (portfile-ts-mode-tests--with-portfile "depends_lib-app"
    (goto-char (point-max))
    (let ((result (portfile-ts-completion-at-point)))
      (should (member "depends_lib-append" (nth 2 result))))))

(ert-deftest portfile-ts-mode-test-indent-tab ()
  "`TAB' (`--indent-tab') dispatches to block, align and continuation."
  ;; At indentation: tree-sitter block indent.
  (portfile-ts-mode-tests--with-portfile "if {${x}} {\na\n}\n"
    (goto-char (point-min))
    (search-forward "a")
    (beginning-of-line)
    (portfile-ts--indent-tab)
    (should (equal (buffer-string) "if {${x}} {\n    a\n}\n")))
  ;; After the command name: align the argument to column 20.
  (portfile-ts-mode-tests--with-portfile "name foo\n"
    (goto-char (point-min))
    (forward-char 5)
    (portfile-ts--indent-tab)
    (should (equal (buffer-string) "name                foo\n")))
  ;; On a continuation line: continuation column wins.
  (portfile-ts-mode-tests--with-portfile
      "checksums rmd160 abc \\\nsha256 def\n"
    (goto-char (point-min))
    (search-forward "sha256")
    (beginning-of-line)
    (portfile-ts--indent-tab)
    (should (equal (buffer-string)
                   "checksums rmd160 abc \\\n                    sha256 def\n"))))

(ert-deftest portfile-ts-mode-test-missing-fontify-region-limited ()
  "Only `MISSING' nodes inside BEG..END get the warning face."
  (portfile-ts-mode-tests--with-portfile "x {x\n"
    (let* ((root (treesit-parser-root-node treesit-primary-parser))
           (node (cdr (car (treesit-query-capture root '((MISSING) @m)))))
           (pos (treesit-node-start node))
           (warn-p (lambda ()
                     (let ((found nil)
                           (i (point-min)))
                       (while (and (< i (point-max)) (not found))
                         (setq found (eq (get-text-property i 'face)
                                         'font-lock-warning-face)
                               i (1+ i)))
                       found))))
      (should (> pos (point-min)))
      ;; Range ending before the node: nothing is marked.
      (portfile-ts--fontify-missing (point-min) (1- pos))
      (should-not (funcall warn-p))
      ;; Range covering the node: the neighbouring char is marked.
      (portfile-ts--fontify-missing (point-min) (point-max))
      (should (funcall warn-p)))))

(provide 'portfile-ts-mode-tests)

;;; portfile-ts-mode-tests.el ends here

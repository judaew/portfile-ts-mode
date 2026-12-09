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
  "Queries changed for the new grammar compile successfully."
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

(provide 'portfile-ts-mode-tests)

;;; portfile-ts-mode-tests.el ends here

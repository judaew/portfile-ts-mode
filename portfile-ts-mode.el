;;; portfile-ts-mode.el --- tree-sitter mode for Portfile -*- lexical-binding: t; -*-

;; Copyright (C) 2026
;;
;; Author: Vadym-Valdis Yudaiev <judaew@outlook.com>
;; URL: https://github.com/judaew/portfile-ts-mode
;; SPDX-License-Identifier: MIT
;; Version: 0.3.2
;; Package-Requires: ((emacs "30.1"))
;; Keywords: languages, macports, portfile

;;; Commentary:
;;
;; `portfile-ts-mode' provides a tree-sitter-based major mode for
;; editing MacPorts Portfiles,
;;
;; Features include syntax highlight, indentation, completion, and
;; navigation between Portfile constructs.  The package also provides
;; commands for common MacPorts operations and livecheck interface for
;; checking versions of ports maintained by a specified maintainer.
;;
;; See `portfile-ts-commands.el' and `portfile-ts-livecheck.el' for
;; details.

;;; Code:

;; TODO: eldoc

(require 'cl-lib)
(require 'treesit)
(require 'json)
(require 'rx)

(autoload 'portfile-ts-edit "portfile-ts-commands" nil t)
(autoload 'portfile-ts-menu "portfile-ts-commands" nil t)
(autoload 'portfile-ts-livecheck "portfile-ts-livecheck" nil t)

(defgroup portfile-ts-mode nil
  "Major mode for MacPorts Portfiles, powered by tree-sitter."
  :prefix "portfile-ts-"
  :group 'languages)

(defcustom portfile-ts-indent-offset 4
  "Indentation inside { } blocks."
  :type 'integer
  :group 'portfile-ts-mode)

(defcustom portfile-ts-argument-indent-offset 20
  "Column where the value of a top-level command is aligned to.
MacPorts Portfiles typically use column 20."
  :type 'integer
  :group 'portfile-ts-mode)

(add-to-list
 'treesit-language-source-alist
 '(portfile "https://github.com/judaew/tree-sitter-portfile"
            :commit "379fa2ac2f040ceae259db6c7e5d6e9965370292")
 t)

;; TODO: details port, format file, goto def/var, goto deps
(defvar-keymap portfile-ts-mode-map
  :parent prog-mode-map)

(define-key portfile-ts-mode-map
            (kbd "C-x c") #'portfile-ts-menu)

(defvar portfile-ts--syntax-table
  (let ((table (make-syntax-table prog-mode-syntax-table)))
    (modify-syntax-entry ?#  "<" table)
    (modify-syntax-entry ?\n ">" table)
    (modify-syntax-entry ?\" "\"" table)
    (modify-syntax-entry ?\\ "\\" table)
    (modify-syntax-entry ?{ "(}" table)
    (modify-syntax-entry ?} "){" table)
    (modify-syntax-entry ?\[ "(]" table)
    (modify-syntax-entry ?\] ")[" table)
    table)
  "Syntax table for `portfile-ts-mode'.")

;;; Regular expressions
;;  -------------------

(defvar portfile-ts--data
  (let* ((dir (file-name-directory
               (or (locate-library "portfile-ts-mode")
                   (error "The 'portfile-ts-mode' is not on load-path"))))
         (file (expand-file-name "portfile-language.json" dir)))
    (unless (file-exists-p file)
      (error "The 'portfile-language.json' not found next to portfile-ts-mode.el: %s" file))
    (with-temp-buffer
      (insert-file-contents file)
      (json-parse-buffer :object-type 'alist :array-type 'list)))
  "Portfile language definitions loaded from portfile-language.json.")

(defun portfile-ts--lang-spec (key)
  "Return the definition of KEY from Portfile language definitions."
  (cdr (assq (intern key) portfile-ts--data)))

(defconst portfile-ts--options
  (delete-dups
   (apply #'append
          (mapcar #'portfile-ts--lang-spec
                  (append
                   (portfile-ts--lang-spec "options")
                   (portfile-ts--lang-spec "portgroups")))))
  "All Portfile keywords from Portfile language definities.")

(defconst portfile-ts--option-regexp
  (concat
   "\\`\\(?:"
   (regexp-opt portfile-ts--options t)
   "\\)"
   ;; Optional modifier suffix (depends_lib-append etc)
   "\\(?:-" (regexp-opt (portfile-ts--lang-spec "modifiers") t) "\\)?"
   "\\'")
  "Regexp matching MacPorts Portfile option names.")

(defconst portfile-ts--builtin-regexp
  (concat "\\`"
          (regexp-opt (delete-dups (portfile-ts--lang-spec "builtins")) t)
          "\\'")
  "Regexp matching built-in Tcl and Port command names.")

(defconst portfile-ts--checksum-type-regexp
  (concat "\\`" (regexp-opt (portfile-ts--lang-spec "checksums_type") t) "\\'")
  "Regexp matching checksum types (rmd160, sha256, size etc).")

(defconst portfile-ts--defun-regexp
  (rx (or "phase_hook" "variant_command" "platform_command"
          "subport_command" "proc_command")))

(defun portfile-ts--node-field-text (node field-name)
  "Return complete source text of NODE children in FIELD-NAME, or nil.
Adjacent word components are represented as multiple children with the
same field name; return their original combined source."
  (let (first last)
    (dolist (child (treesit-node-children node t))
      (when (equal (treesit-node-field-name child) field-name)
        (unless first
          (setq first child))
        (setq last child)))
    (when first
      (buffer-substring-no-properties
       (treesit-node-start first)
       (treesit-node-end last)))))

(defun portfile-ts--defun-name (node)
  "Return display name for Portfile definition NODE."
  (let ((type (treesit-node-type node)))
    (cond
     ((equal type "platform_command")
      (let ((platform (portfile-ts--node-field-text node "platform"))
            (arch
             (cl-loop for child in (treesit-node-children node t)
                      when (equal (treesit-node-field-name child) "arch")
                      collect (treesit-node-text child))))
        (when platform
          (mapconcat #'identity (cons platform arch) " "))))
     (t
      (portfile-ts--node-field-text
       node
       (pcase type
         ("proc_command" "proc_name")
         ("variant_command" "variant")
         ("subport_command" "subport")
         ("portgroup_command" "group")
         ("phase_hook" "name")
         (_ "name")))))))

;;; Font lock
;;  ---------

(defconst portfile-ts--word-patterns
  (vector
   '(simple_word)
   '(quoted_word)
   '(braced_word)
   '(command_substitution)
   '(variable_substitution)
   '(escaped_character)
   '(negated_word)
   '(unpack))
  "Tree-sitter query alternation for named shapes reachable through `_word'.")

(defvar portfile-ts--font-lock-rules
  (treesit-font-lock-rules
   :default-language 'portfile

   :feature 'comment
   '((comment) @font-lock-comment-face)

   :feature 'string
   '((quoted_word) @font-lock-string-face
     (braced_word_simple) @font-lock-string-face
     (raw_braced_word) @font-lock-string-face
     (((command name: (simple_word) @cmd
                arguments: (word_list) @font-lock-string-face))
      (:match "\\`\\(?:long_\\)?description\\'" @cmd)))

   :feature 'keyword
   '((portsystem_command "PortSystem" @font-lock-keyword-face)
     (portgroup_command  "PortGroup" @font-lock-keyword-face)
     (variant_command    "variant" @font-lock-keyword-face)
     (variant_command    "requires" @font-lock-keyword-face)
     (variant_command    "conflicts" @font-lock-keyword-face)
     (variant_command    "description" @font-lock-keyword-face)
     (platform_command   "platform" @font-lock-keyword-face)
     (subport_command    "subport" @font-lock-keyword-face)
     (phase_hook name: (phase_name) @font-lock-keyword-face)
     (if_command      "if" @font-lock-keyword-face)
     (if_command      "then" @font-lock-keyword-face)
     (elseif_clause   "elseif" @font-lock-keyword-face)
     (elseif_clause   "then" @font-lock-keyword-face)
     (else_clause     "else" @font-lock-keyword-face)
     (foreach_command "foreach" @font-lock-keyword-face)
     (while_command   "while" @font-lock-keyword-face)
     (for_command     "for" @font-lock-keyword-face)
     (switch_command  "switch" @font-lock-keyword-face)
     (switch_command  "--" @font-lock-keyword-face)
     (switch_command  "-exact" @font-lock-keyword-face)
     (switch_command  "-glob" @font-lock-keyword-face)
     (switch_command  "-regexp" @font-lock-keyword-face)
     (switch_command  "-nocase" @font-lock-keyword-face)
     (switch_command  "-matchvar" @font-lock-keyword-face)
     (switch_command  "-indexvar" @font-lock-keyword-face)
     (proc_command    "proc" @font-lock-keyword-face))

   ;; Fallback: anything not matched by builtin/property below.
   :feature 'function
   `((command name: ,portfile-ts--word-patterns @font-lock-function-call-face))

   :feature 'builtin
   :override t
   `((reinplace_command "reinplace" @font-lock-builtin-face)
     (((command name: (simple_word) @font-lock-builtin-face
                ))
       (:match ,portfile-ts--builtin-regexp
               @font-lock-builtin-face)))

   :feature 'property
   :override t
   `((livecheck_regex_command "livecheck.regex" @font-lock-property-name-face)
     (livecheck_regex_command name: (simple_word) @font-lock-property-name-face)
     (command "license" @font-lock-property-name-face)
     (command "platforms" @font-lock-property-name-face)
     (command "maintainers" @font-lock-property-name-face)
     (((command name: (simple_word) @font-lock-property-name-face
                ))
      (:match ,portfile-ts--option-regexp
              @font-lock-property-name-face)))

   :feature 'variable
   :override t
   `((variable_substitution) @font-lock-variable-name-face
     (switch_command matchvar: (_) @font-lock-variable-name-face)
     (switch_command indexvar: (_) @font-lock-variable-name-face)
     ;; Target variable of `set foo ...`
     (((command name: (simple_word) @cmd
                arguments: (word_list (simple_word)
                                      @font-lock-variable-name-face)))
      (:match "\\`set\\'" @cmd)))

   :feature 'escape
   :override t
   '((escaped_character) @font-lock-escape-face)

   :feature 'number
   '(((simple_word) @font-lock-number-face
      (:match "\\`[0-9][0-9.]*\\'" @font-lock-number-face)))

   :feature 'operator
   '((unpack) @font-lock-operator-face
     (negated_word "!" @font-lock-operator-face)
     (command_substitution ["[" "]"] @font-lock-operator-face)
     (quoted_word "$[" @font-lock-operator-face)
     (quoted_word "]" @font-lock-operator-face))

   :feature 'link
   '(((simple_word) @link
      (:match "\\`\\(?:https?\\|ftp\\|rsync\\)://" @link)))

   :feature 'checksum
   `(((command name: (simple_word) @cmd
               arguments: (word_list (simple_word) @font-lock-type-face))
      (:match "\\`checksums\\'" @cmd)
      (:match ,portfile-ts--checksum-type-regexp
              @font-lock-type-face)))

   :feature 'definition
   `((proc_command proc_name: ,portfile-ts--word-patterns @font-lock-function-name-face)
     (variant_command variant: ,portfile-ts--word-patterns @font-lock-constant-face)
     (subport_command subport: ,portfile-ts--word-patterns @font-lock-constant-face)
     (portgroup_command group: ,portfile-ts--word-patterns @font-lock-type-face)
     (switch_pair pattern: (_) @font-lock-constant-face))

   :feature 'error
   :override t
   '((ERROR) @font-lock-warning-face
     (MISSING) @font-lock-warning-face)))

;;; Comment navigation
;;  -----------------

(defun portfile-ts--comment-nodes ()
  "Return tree-sitter comment nodes in `treesit-primary-parser', sorted."
  (when treesit-primary-parser
    (sort
     (mapcar #'cdr
             (treesit-query-capture
              (treesit-parser-root-node treesit-primary-parser)
              '((comment) @comment)))
     (lambda (a b)
       (< (treesit-node-start a) (treesit-node-start b))))))

(defun portfile-ts--whitespace-between-p (beg end)
  "Return non-nil if BEG..END in current buffer contains only whitespace."
  (or (<= end beg)
      (string-match-p
       "\\`[ \t\r\n\f]*\\'"
       (buffer-substring-no-properties beg end))))

(defun portfile-ts--scan-forward-comments (remaining comments)
  "Skip REMAINING comments from point; COMMENTS are sorted comment nodes."
  (if (zerop remaining)
      t
    (let ((point (point)))
      (when-let* ((node
                   (or
                    (cl-find-if
                     (lambda (node)
                       (and (<= (treesit-node-start node) point)
                            (< point (treesit-node-end node))))
                     comments)
                    (cl-find-if
                     (lambda (node)
                       (and (>= (treesit-node-start node) point)
                            (portfile-ts--whitespace-between-p
                             point (treesit-node-start node))))
                     comments))))
        (goto-char (treesit-node-end node))
        (portfile-ts--scan-forward-comments (1- remaining) comments)))))

(defun portfile-ts--scan-backward-comments (remaining comments)
  "Skip REMAINING comments backward; COMMENTS are sorted comment nodes."
  (if (zerop remaining)
      t
    (let* ((point (point))
           (reversed (reverse comments))
           (node
            (or
             (cl-find-if
              (lambda (node)
                (and (< (treesit-node-start node) point)
                     (< point (treesit-node-end node))))
              comments)
             (cl-find-if
              (lambda (node)
                (and (<= (treesit-node-end node) point)
                     (portfile-ts--whitespace-between-p
                      (treesit-node-end node) point)))
              reversed))))
      (when node
        (goto-char (treesit-node-start node))
        (portfile-ts--scan-backward-comments (1- remaining) comments)))))

(defun portfile-ts--forward-comment-positive (count)
  "Move forward across COUNT comments, returning non-nil on success."
  (let ((original-point (point))
        (comments (portfile-ts--comment-nodes)))
    (if (portfile-ts--scan-forward-comments count comments)
        t
      (goto-char original-point)
      nil)))

(defun portfile-ts--forward-comment-negative (count)
  "Move backward across COUNT comments, returning non-nil on success."
  (let ((original-point (point))
        (comments (portfile-ts--comment-nodes)))
    (if (portfile-ts--scan-backward-comments count comments)
        t
      (goto-char original-point)
      nil)))

(defun portfile-ts--forward-comment (count)
  "Portfile `forward-comment-function' honoring escaped LF and CRLF."
  (let ((n (or count 1)))
    (cond
     ((zerop n)
      (let ((forward-comment-function nil))
        (forward-comment 0)))
     ((minusp n)
      (if comment-end-can-be-escaped
          (portfile-ts--forward-comment-negative (- n))
        (let ((forward-comment-function nil))
          (forward-comment n))))
     (t
      (if comment-end-can-be-escaped
          (portfile-ts--forward-comment-positive n)
        (let ((forward-comment-function nil))
          (forward-comment n)))))))

;;; Synthetic incomplete-token highlighting
;;  -------------------------------------

(defun portfile-ts--previous-nonspace-position (pos)
  "Return position of previous non-whitespace character before POS."
  (let ((p (min pos (point-max))))
    (while (and (> p (point-min))
                (memq (char-before p) '(?\s ?\t ?\n ?\r ?\f)))
      (setq p (1- p)))
    (when (> p (point-min))
      (1- p))))

(defun portfile-ts--fontify-missing (_beg _end)
  "Mark an existing character next to zero-width `MISSING' nodes."
  (when treesit-primary-parser
    (let ((root (treesit-parser-root-node treesit-primary-parser)))
      (dolist (capture (treesit-query-capture root '((MISSING) @missing)))
        (let* ((node (cdr capture))
               (start (treesit-node-start node))
               (end (treesit-node-end node)))
          (unless (< start end)
            (when-let* ((target
                         (or (portfile-ts--previous-nonspace-position start)
                             (and (< start (point-max)) start))))
              (put-text-property target (1+ target)
                                 'face 'font-lock-warning-face))))))))

(defun portfile-ts--fontify-region (beg end &optional loudly)
  "Fontify BEG..END, then mark synthetic `MISSING' insertion points."
  (let ((result (font-lock-default-fontify-region beg end loudly)))
    (portfile-ts--fontify-missing beg end)
    result))

;;; Indentation
;;  ----------

(defun portfile-ts--argument-indent (node parent _bol)
  "Indent NODE or PARENT relative to the column after the command."
  (let ((node (or node parent)))
    (when-let* ((command (treesit-parent-until node "command")))
      (while (not (treesit-node-eq (treesit-node-parent node) command))
        (setq node (treesit-node-parent node)))
      (unless (member (treesit-node-field-name node) '("name" "body"))
        (cons (treesit-node-start command)
              portfile-ts-argument-indent-offset)))))

(defun portfile-ts--continuation-command-name ()
  "Return command name for the command started on the previous line."
  (save-excursion
    (forward-line -1)
    (back-to-indentation)
    (let ((name (symbol-at-point)))
      (when name (symbol-name name)))))

(defun portfile-ts--option-like-p (name)
  "Return non-nil when NAME looks like a Portfile option/keyword."
  (and name
       (or (string-match-p portfile-ts--option-regexp name)
           (member name '("license" "platforms" "maintainers")))))

(defun portfile-ts--indent-continuation-column ()
  "Return indentation column for a continuation line, or nil."
  (let ((bol (line-beginning-position)))
    (when (save-excursion
            (goto-char bol)
            (and (zerop (forward-line -1))
                 (progn (end-of-line) (eq (char-before) ?\\))))
      (let* ((prev-indent (save-excursion
                            (forward-line -1)
                            (current-indentation)))
             (first-continuation
              (save-excursion
                (goto-char bol)
                (if (zerop (forward-line -2))
                    (progn (end-of-line) (not (eq (char-before) ?\\)))
                  t)))
             (cmd (and first-continuation (portfile-ts--continuation-command-name))))
        (cond
         ((not first-continuation) prev-indent)
         ;; long_description is a MacPorts special case: continuation is
         ;; indented by +4 from the command line, not to argument column.
         ((equal cmd "long_description")
          (+ prev-indent portfile-ts-indent-offset))
         ;; Portfile options align continuation values to the argument
         ;; column (same style as top-level), even inside blocks.
         ((portfile-ts--option-like-p cmd)
          portfile-ts-argument-indent-offset)
         ;; Command invocations (reinplace/xinstall/...) continue with +4.
         (t (+ prev-indent portfile-ts-indent-offset)))))))

(defun portfile-ts--indent-tab ()
  "Indent line or align command arguments."
  (interactive)
  (let ((bol (line-beginning-position))
        (continuation (portfile-ts--indent-continuation-column)))
    (cond
     (continuation
      (indent-line-to continuation))

     ;; Line indentation
     ((<= (point) (+ bol (current-indentation)))
      (treesit-indent))

     ;; Align after command name
     ((let* ((node (save-excursion
                     (goto-char bol)
                     (skip-chars-forward " \t")
                     (treesit-node-at (point))))
             (command (and node
                           (treesit-parent-until node "command")))
             (name (and command
                        (treesit-node-child-by-field-name command "name"))))
        (and command name (>= (point) (treesit-node-end name))
             (save-excursion
               (skip-chars-backward " \t")
               (= (point) (treesit-node-end name)))))
      (indent-to (+ (current-indentation)
                    portfile-ts-argument-indent-offset)))
     (t (indent-relative)))))

(defun portfile-ts--align-command-arguments ()
  "Align first argument after command name on current line."
  (let ((bol (line-beginning-position))
        (current-line (line-number-at-pos)))
    (save-excursion
      (goto-char bol)
      (skip-chars-forward " \t")
      (when-let* ((node (treesit-node-at (point)))
                  (command (treesit-parent-until node "command"))
                  (name (treesit-node-child-by-field-name command "name"))
                  (arguments
                   (treesit-node-child-by-field-name command "arguments")))
        (let ((name-start (treesit-node-start name))
              (name-end (treesit-node-end name))
              (arguments-start (treesit-node-start arguments)))
          (when (and (not (eq (char-before (line-end-position)) ?\\))
                     (>= name-start bol)
                     (< name-end arguments-start)
                     (= current-line (line-number-at-pos name-start))
                     (= current-line (line-number-at-pos name-end))
                     (= current-line (line-number-at-pos arguments-start))
                     (portfile-ts--whitespace-between-p name-end arguments-start))
            (let* ((name-start-column
                    (save-excursion
                      (goto-char name-start)
                      (current-column)))
                   (name-end-column
                    (save-excursion
                      (goto-char name-end)
                      (current-column)))
                   (target-column
                    (+ name-start-column portfile-ts-argument-indent-offset))
                   (spaces (max 0 (- target-column name-end-column))))
              (delete-region name-end arguments-start)
              (goto-char name-end)
              (insert (make-string spaces ?\s)))))))))

(defun portfile-ts--indent-region (beg end &optional _loudly)
  "Indent region while preserving continuation-line alignment."
  (save-excursion
    (goto-char beg)
    (setq beg (line-beginning-position))
    (goto-char end)
    (unless (bolp)
      (forward-line 1))
    (let ((end-marker (copy-marker (point))))
      (goto-char beg)
      (while (< (point) end-marker)
        (if (portfile-ts--indent-continuation-column)
            (indent-line-to (portfile-ts--indent-continuation-column))
          (treesit-indent)
          (portfile-ts--align-command-arguments))
        (forward-line 1))
      (set-marker end-marker nil))))

(defun portfile-ts--indent-rules ()
  "Return tree-sitter indent rules for `portfile-ts-mode'."
  '((portfile
     ((node-is "}") parent-bol 0 portfile-ts--argument-indent)
     ((parent-is "if_command") parent-bol portfile-ts-indent-offset)
     ((parent-is "braced_word") parent-bol portfile-ts-indent-offset)
     ((parent-is "braced_script") parent-bol portfile-ts-indent-offset)
     ((parent-is "source_file") column-0 0))))

;;; Imenu
;;  -----

;; Connected in `portfile-ts-mode' using `treesit-simple-imenu-settings'.

;;; Completion
;;  ----------

(defconst portfile-ts--completion-candidates
  (let* ((phases (portfile-ts--lang-spec "phases"))
         (mods   (portfile-ts--lang-spec "modifiers"))
         (opts   portfile-ts--options))
    (delete-dups
     (append
      opts
      ;; option + modifier variants (depends_lib-append and etc)
      (apply #'append
             (mapcar (lambda (o)
                       (mapcar (lambda (m) (concat o "-" m)) mods))
                     opts))
      (portfile-ts--lang-spec "portgroups")
      (delete-dups (portfile-ts--lang-spec "builtins"))
      (append phases
              (mapcar (lambda (p) (concat "pre-" p)) phases)
              (mapcar (lambda (p) (concat "post-" p)) phases)))))
  "Completion candidates built from Portfile language definitions.")

(defun portfile-ts-completion-at-point ()
  "Complete Portfile keywords at point."
  (let ((start (save-excursion (skip-chars-backward "[:alnum:]_.-") (point))))
    (list start (point) portfile-ts--completion-candidates
          :exclusive 'no)))

;;; Mode
;;  ----

;;;###autoload
(define-derived-mode portfile-ts-mode prog-mode "Portfile"
  "Major mode for editing MacPorts Portfiles, powered by tree-sitter."
  :syntax-table portfile-ts--syntax-table

  ;; `treesit-ready-p' also checks for buffer size
  (when (and (treesit-ensure-installed 'portfile)
             (treesit-ready-p 'portfile))
    (setq treesit-primary-parser (treesit-parser-create 'portfile))

    ;; Comments
    (setq-local comment-start "# ")
    (setq-local comment-end "")
    (setq-local comment-start-skip (rx "#" (* (syntax whitespace))))
    (setq-local comment-start-line-regexp comment-start-skip)
    (setq-local comment-end-can-be-escaped t)
    (setq-local forward-comment-function #'portfile-ts--forward-comment)

    ;; Font-lock
    (setq-local treesit-font-lock-settings portfile-ts--font-lock-rules)
    (setq-local treesit-font-lock-feature-list
                ;; font-lock in 4 levels
                '((comment)
                  (keyword string function)
                  (builtin property variable definition
                           escape number operator link checksum)
                  (error)))

    ;; Indent
    (setq-local indent-tabs-mode nil)
    (setq-local tab-width portfile-ts-indent-offset)
    (setq-local treesit-simple-indent-rules (portfile-ts--indent-rules))

    ;; Completion
    (setq-local completion-at-point-functions
                (cons #'portfile-ts-completion-at-point
                      completion-at-point-functions))

    ;; Navigation, outline, Imenu
    (setq-local treesit-thing-settings
                `((portfile (defun ,portfile-ts--defun-regexp))))
    (setq-local treesit-outline-predicate portfile-ts--defun-regexp)
    (setq-local treesit-defun-name-function #'portfile-ts--defun-name)
    (setq-local treesit-simple-imenu-settings
                '(("Functions" "proc_command" nil nil)
                  ("Variants" "variant_command" nil nil)
                  ("Subports" "subport_command" nil nil)
                  ("Phases" "phase_hook" nil nil)
                  ("Platforms" "platform_command" nil nil)
                  ("PortGroups" "portgroup_command" nil nil)))

    ;; Clickable URLs (homepage, master_sites etc)
    (goto-address-prog-mode 1)

    (treesit-major-mode-setup)
    (setq-local font-lock-fontify-region-function #'portfile-ts--fontify-region)

    ;; Set `indent-line' and `indent-region' after `treesit-major-mode-setup'
    (setq-local indent-line-function #'portfile-ts--indent-tab)
    (setq-local indent-region-function #'portfile-ts--indent-region)))

;; A Portfile starts with a vim modeline (mode: tcl); don't offer it
;; as file local variables, it would override this major mode
(add-to-list 'inhibit-local-variables-regexps "\\(?:^\\|/\\)Portfile\\'")

;;;###autoload
(add-to-list 'auto-mode-alist '("/Portfile\\'" . portfile-ts-mode))

(provide 'portfile-ts-mode)

;;; portfile-ts-mode.el ends here

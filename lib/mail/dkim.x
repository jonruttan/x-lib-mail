; dkim.x -- Dkim: DomainKeys Identified Mail signatures (RFC 6376).
;
; A signer adds a DKIM-Signature field to a message: a hash of its body and a
; signature over the fields it names and over the signature field itself, by
; a key whose public half the signing domain publishes in DNS as a TXT record
; at SELECTOR._domainkey.DOMAIN.  A receiver fetches the record and checks.
;
; Canonicalisation is relaxed for both the header and the body (RFC 6376
; 3.4.2 and 3.4.4), the form that survives the whitespace other servers
; rewrite.  Two algorithms: rsa-sha256 (RFC 8301) and ed25519-sha256
; (RFC 8463), chosen by the key's kind as X509 private-key reads it.
;
; The modules' names for private helpers are global to the bundle, so each
; here starts with %dkim-.
(module mail/dkim)

(import x/core/doors char->int int+ int- int/ int< int= str-byte-len str-byte-ref str-byte-sub)
(import x/type/assoc)
(import x/sys/posix)
(import x/codec/base64)
(import x/codec/bytes)
(import x/codec/der)
(import x/codec/sha256)
(import x/codec/rsa)
(import x/codec/ed25519)
(import mail/message)

(def %dkim-fail (fn (_ what data) (Err raise (lit value) (Str8 append "Dkim: " what) data)))

(def %dkim-opt (fn (_ key opts) (let ((p (Assoc find key opts))) (if (null? p) () (rest p)))))

(def %dkim-byte (fn (_ s i) (char->int (str-byte-ref s i))))

(def %dkim-wsp? (fn (_ c) (if (int= c 32) #t (int= c 9))))

; A region's bytes as a STRING.
(def %dkim-text (fn (_ r) (str-byte-sub (first r) (first (rest r)) (first (rest (rest r))))))

(def %dkim-b64 (fn (_ r) (%dkim-text (Base64 encode-region r))))

; The SHA-256 digest of a STRING's bytes, as a region.
(def %dkim-sha (fn (_ s) (Bytes region (Sha256 bytes-n s (str-byte-len s)) 0 32)))

; s with each run of spaces and tabs made one space and none at either end.
; Most text has no run and no tab: it is answered as it is.
(def %dkim-squeeze
  (fn (_ s)
    (def n (str-byte-len s))
    (if (and (null? (Bytes find s "\t")) (null? (Bytes find s "  "))
             (or (int= n 0) (not (or (%dkim-wsp? (%dkim-byte s 0)) (%dkim-wsp? (%dkim-byte s (int- n 1)))))))
      s
      (do (def w (Bytes writer))
          (let go ((i 0) (gap #f))
            (when (int< i n)
              (let ((c (%dkim-byte s i)))
                (if (%dkim-wsp? c) (go (int+ i 1) #t)
                  (do (when (and gap (int< 0 (Bytes size w))) (Bytes put-u8 w 32))
                      (Bytes put-u8 w c)
                      (go (int+ i 1) #f))))))
          (%dkim-text (Bytes written w))))))

; --- canonical forms

; A field as relaxed header canonicalisation writes it: the name in lower
; case, a colon, the value unfolded with its runs of space made one and none
; at its ends.  Message parse has already unfolded the value.
(def %dkim-field (fn (_ name value) (Str8 append (Str8 downcase (Str8 trim name)) ":" (%dkim-squeeze value))))

; The line of s from at to its LF, its line end taken off, and where the next
; line starts: (LINE . NEXT).
(def %dkim-line
  (fn (_ s at n)
    (def nl (Bytes find (Bytes region s at (int- n at)) "\n"))
    (def end (if (null? nl) n (int+ at nl)))
    (def stop (if (int< at end) (if (int= (%dkim-byte s (int- end 1)) 13) (int- end 1) end) end))
    (pair (str-byte-sub s at (int- stop at)) (if (null? nl) n (int+ end 1)))))

; The body as relaxed body canonicalisation writes it: each line's runs of
; space made one and its trailing space dropped, the empty lines at the end
; dropped, each line ended with CRLF.  An empty body stays empty.
(def %dkim-body
  (fn (_ body)
    (def n (str-byte-len body))
    (def lines
      (let go ((at 0) (acc ()))
        (if (int< at n)
          (let ((l (%dkim-line body at n))) (go (rest l) (pair (%dkim-squeeze (first l)) acc)))
          acc)))
    (def kept (let drop ((l lines)) (if (and (not (null? l)) (int= (str-byte-len (first l)) 0)) (drop (rest l)) l)))
    (Str8 join "" (List map (fn (_ s) (Str8 append s "\r\n")) (List reverse kept)))))

(def %dkim-nth (fn (self l k) (match ((null? l) ()) ((int= k 0) (first l)) (#t (self (rest l) (int- k 1))))))

; The fields the names pick, in the names' order: a name's first use takes
; its last field, its next use the one above that, and a name with no field
; left picks nothing (RFC 6376 5.4.2).
(def %dkim-pick
  (fn (_ fields names)
    (let go ((ns names) (seen ()) (acc ()))
      (if (null? ns) (List reverse acc)
        (let ((nm (first ns)))
          (def k (List length (List filter (fn (_ s) (Str8 ci=? s nm)) seen)))
          (def f (%dkim-nth (List reverse (List filter (fn (_ x) (Str8 ci=? (first x) nm)) fields)) k))
          (go (rest ns) (pair nm seen) (if (null? f) acc (pair f acc))))))))

; What is signed: the picked fields, each canonical with CRLF after it, then
; the signature field itself, its b= value empty and no CRLF (RFC 6376 3.7).
(def %dkim-signed
  (fn (_ fields names sig-value)
    (Str8 append
      (Str8 join "" (List map (fn (_ f) (Str8 append (%dkim-field (first f) (rest f)) "\r\n")) (%dkim-pick fields names)))
      (%dkim-field "DKIM-Signature" sig-value))))

; --- tags

; A tag list's (NAME . VALUE) pairs, each trimmed, the empty ones skipped.
(def %dkim-tags
  (fn (_ s)
    (List fold-right
      (fn (_ acc piece)
        (def eq (Str8 index-of "=" piece))
        (if (or (null? eq) (< eq 0)) acc
          (pair (pair (Str8 trim (str-byte-sub piece 0 eq))
                      (Str8 trim (str-byte-sub piece (int+ eq 1) (int- (str-byte-len piece) (int+ eq 1)))))
                acc)))
      () (Str8 split ";" s))))

(def %dkim-tag (fn (_ name tags) (let ((p (Assoc find name tags))) (if (null? p) () (rest p)))))

; s with its spaces and tabs taken out, as base64 in a tag is read.
(def %dkim-solid (fn (_ s) (Str8 join "" (List filter (fn (_ p) (not (Str8 =? p ""))) (Str8 split " " (Str8 replace "\t" " " s))))))

; A signature field's value with the b= tag's value taken out, "b=" kept.
(def %dkim-blank-b
  (fn (_ value)
    (Str8 join ";"
      (List map
        (fn (_ piece)
          (def eq (Str8 index-of "=" piece))
          (if (and (not (null? eq)) (<= 0 eq) (Str8 =? (Str8 trim (str-byte-sub piece 0 eq)) "b"))
            (str-byte-sub piece 0 (int+ eq 1))
            piece))
        (Str8 split ";" value)))))

; --- keys

(def %dkim-alg
  (fn (_ key)
    (match ((eq? (first key) (lit rsa)) "rsa-sha256")
           ((eq? (first key) (lit ed25519)) "ed25519-sha256")
           (#t (%dkim-fail "a key that is neither RSA nor Ed25519" (first key))))))

(def %dkim-sign-digest
  (fn (_ key digest)
    (if (eq? (first key) (lit rsa))
      (Rsa sign-pkcs1 (first (rest key)) (first (rest (rest (rest key)))) (lit sha256) digest)
      (Bytes region (Ed25519 sign (first (rest key)) (first digest) (first (rest digest)) 32) 0 64))))

; DER: a length, then an element of a tag and contents (X.690 8.1.3).
(def %dkim-der-len
  (fn (_ n)
    (match ((< n 128) (list n))
           ((< n 256) (list 129 n))
           (#t (list 130 (int/ n 256) (int- n (* 256 (int/ n 256))))))))

(def %dkim-der (fn (_ tag body) (Bytes join (Bytes of-list (pair tag (%dkim-der-len (Bytes length body)))) body)))

; A big-endian unsigned number as a DER INTEGER: its leading zero bytes
; dropped, one put back when the top bit is set.
(def %dkim-der-int
  (fn (_ r)
    (def lead (let go ((i 0)) (if (and (< i (- (Bytes length r) 1)) (= (Bytes ref r i) 0)) (go (+ i 1)) i)))
    (def v (Bytes sub r lead (- (Bytes length r) lead)))
    (%dkim-der 2 (if (< (Bytes ref v 0) 128) v (Bytes join (Bytes of-list (list 0)) v)))))

; rsaEncryption's AlgorithmIdentifier: OID 1.2.840.113549.1.1.1 and NULL
; parameters (RFC 3279 2.3.1).
(def %dkim-rsa-alg (Bytes of-hex "300d06092a864886f70d0101010500"))

; An RSA public key as DKIM publishes it: a SubjectPublicKeyInfo (RFC 5280
; 4.1.2.7) holding RSAPublicKey (RFC 8017 A.1.1), DER.
(def %dkim-spki
  (fn (_ n e)
    (%dkim-der 48
      (Bytes join %dkim-rsa-alg
        (%dkim-der 3 (Bytes join (Bytes of-list (list 0))
                                 (%dkim-der 48 (Bytes join (%dkim-der-int n) (%dkim-der-int e)))))))))

; The (N E) of a SubjectPublicKeyInfo, or of a bare RSAPublicKey.
(def %dkim-rsa-public
  (fn (_ der)
    (def top (Der items (first (rest (Der read der)))))
    (def inner (if (= (first (first top)) 48)
                 (Der items (first (rest (Der read (Der bits (first (rest (first (rest top)))))))))
                 top))
    (list (first (rest (first inner))) (first (rest (first (rest inner)))))))

(def %dkim-verify-digest
  (fn (_ alg p digest sig)
    (match
      ((Str8 =? alg "rsa-sha256")
        (let ((ne (%dkim-rsa-public p))) (Rsa verify-pkcs1 (first ne) (first (rest ne)) (lit sha256) digest sig)))
      ((Str8 =? alg "ed25519-sha256")
        (and (= (Bytes length p) 32) (= (Bytes length sig) 64)
             (Ed25519 verify (first (Bytes copy p)) (first (Bytes copy sig)) (first digest) (first (rest digest)) 32)))
      (#t (%dkim-fail "an algorithm this code does not know" alg)))))

; The fields signed when none are named (RFC 6376 5.4.1's list, those that
; carry what a reader sees), From and Subject named again so that a second
; one added later breaks the signature (RFC 6376 8.15).
(def %dkim-names
  (list "from" "to" "cc" "subject" "date" "message-id" "mime-version" "content-type"
        "content-transfer-encoding" "reply-to" "in-reply-to" "references"))

(def %dkim-default-names
  (fn (_ fields)
    (def have (List filter (fn (_ nm) (List any? (fn (_ f) (Str8 ci=? (first f) nm)) fields)) %dkim-names))
    (List append have (List filter (fn (_ nm) (List any? (fn (_ h) (Str8 =? h nm)) have)) (list "from" "subject")))))

; "Name: value" for the signature field, folded before a space so that a
; line stays within 78 bytes where it can, the b= value cut at 64 bytes
; (whitespace inside a tag value is ignored, RFC 6376 3.2).
(def %dkim-chunks
  (fn (self s)
    (def n (str-byte-len s))
    (if (< n 65) (list s) (pair (str-byte-sub s 0 64) (self (str-byte-sub s 64 (- n 64)))))))

(def %dkim-fold
  (fn (_ words)
    (let go ((ws words) (line "DKIM-Signature:") (acc ""))
      (if (null? ws) (Str8 append acc line "\r\n")
        (let ((w (first ws)))
          (if (< 78 (+ (str-byte-len line) 1 (str-byte-len w)))
            (go (rest ws) (Str8 append " " w) (Str8 append acc line "\r\n"))
            (go (rest ws) (Str8 append line " " w) acc)))))))

(def-class Dkim ()
  (doc "DKIM signatures (RFC 6376), relaxed/relaxed, rsa-sha256 (RFC 8301) or ed25519-sha256 (RFC 8463): sign a message, check one against a key record, and write the record a domain publishes."
    (sample "(Dkim sign text (list (pair 'domain \"example.org\") (pair 'selector \"mail\") (pair 'key (X509 private-key pem))))" "\"DKIM-Signature: v=1; a=rsa-sha256; ...\\r\\n\"")
    (see sign verify record))
  (static
    (method body-hash (self (param text STRING "A message"))
      (doc "The bh= value of a message: the base64 SHA-256 of its body under relaxed body canonicalisation."
        (returns STRING "Base64 text")
        (example "(Dkim body-hash \"A: 1\\r\\n\\r\\n\")" "\"47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU=\""))
      (%dkim-b64 (%dkim-sha (%dkim-body (Message body (Message parse text))))))

    (method sign (self (param text STRING "A message: header lines, a blank line, the body")
                       (param opts ALIST "(domain . D) and (selector . S), the d= and s= tags; (key . KEY), as X509 private-key reads it; (time . SECONDS), default now; (headers . NAMES), the fields signed, default those of a reader's view present, From and Subject again; (identity . I), the i= tag, default none"))
      (doc "The DKIM-Signature field for the message, as a header line ending CRLF and folded, to be put before the message's other fields. The algorithm is the key's: rsa-sha256 for an RSA key, ed25519-sha256 for an Ed25519 one. Tags in order: v a c d i q s t h bh b. A missing domain, selector or key, or a key of another kind, raises a label 'value Err."
        (returns STRING "The header line")
        (sample "(Dkim sign text opts)" "\"DKIM-Signature: v=1; a=ed25519-sha256; c=relaxed/relaxed; d=...\\r\\n b=...\\r\\n\""))
      (def key (%dkim-opt (lit key) opts))
      (def domain (%dkim-opt (lit domain) opts))
      (def selector (%dkim-opt (lit selector) opts))
      (when (or (null? key) (null? domain) (null? selector)) (%dkim-fail "sign needs domain, selector and key" ()))
      (def alg (%dkim-alg key))
      (def m (Message parse text))
      (def fields (Message fields m))
      (def names (let ((h (%dkim-opt (lit headers) opts))) (if (null? h) (%dkim-default-names fields) (List map (fn (_ s) (Str8 downcase s)) h))))
      (def when-signed (let ((t (%dkim-opt (lit time) opts))) (if (null? t) (first (Sys time-of-day)) t)))
      (def identity (%dkim-opt (lit identity) opts))
      (def tags
        (List append
          (list "v=1" (Str8 append "a=" alg) "c=relaxed/relaxed" (Str8 append "d=" domain))
          (if (null? identity) () (list (Str8 append "i=" identity)))
          (list "q=dns/txt" (Str8 append "s=" selector) (Str8 append "t=" (Str8 str when-signed))
                (Str8 append "h=" (Str8 join ":" names))
                (Str8 append "bh=" (%dkim-b64 (%dkim-sha (%dkim-body (Message body m))))))))
      (def unsigned (Str8 append (Str8 join "; " tags) "; b="))
      (def sig (%dkim-b64 (%dkim-sign-digest key (%dkim-sha (%dkim-signed fields names unsigned)))))
      (def chunks (%dkim-chunks sig))
      (%dkim-fold
        (List append
          (List map (fn (_ t) (Str8 append t ";")) tags)
          (list (Str8 append "b=" (first chunks)))
          (rest chunks))))

    (method verify (self (param text STRING "A message holding a DKIM-Signature field")
                         (param record STRING "The signer's key record, the TXT text at SELECTOR._domainkey.DOMAIN"))
      (doc "Whether the message's first DKIM-Signature checks under the key the record publishes: the body hash and the signature, relaxed/relaxed, rsa-sha256 or ed25519-sha256. #f when there is no signature field, the body hash differs, the signature does not check, or the record's key is revoked (empty p=). It does not look the record up and does not judge the tags that are policy (d= against From, x= expiry); a canonicalisation other than relaxed/relaxed raises a label 'value Err."
        (returns BOOL "#t when the signature checks")
        (sample "(Dkim verify signed (Dkim record key))" "#t"))
      (def m (Message parse text))
      (def value (Message field m "DKIM-Signature"))
      (if (null? value) #f
        (do
          (def tags (%dkim-tags value))
          (unless (Str8 =? (%dkim-tag "c" tags) "relaxed/relaxed")
            (%dkim-fail "a canonicalisation other than relaxed/relaxed" (%dkim-tag "c" tags)))
          (def key-tags (%dkim-tags record))
          (def p (let ((s (%dkim-tag "p" key-tags))) (if (null? s) "" (%dkim-solid s))))
          (def bh (%dkim-solid (let ((s (%dkim-tag "bh" tags))) (if (null? s) "" s))))
          (def b (%dkim-solid (let ((s (%dkim-tag "b" tags))) (if (null? s) "" s))))
          (def names (List map (fn (_ s) (Str8 trim s)) (Str8 split ":" (let ((s (%dkim-tag "h" tags))) (if (null? s) "" s)))))
          (and (not (Str8 =? p ""))
               (Str8 =? bh (%dkim-b64 (%dkim-sha (%dkim-body (Message body m)))))
               (%dkim-verify-digest (%dkim-tag "a" tags) (Base64 decode-region p)
                 (%dkim-sha (%dkim-signed (Message fields m) names (%dkim-blank-b value)))
                 (Base64 decode-region b))))))

    (method record (self (param key LIST "A key as X509 private-key reads it: (rsa N E D) or (ed25519 SEED)"))
      (doc "The TXT record publishing the key's public half, for SELECTOR._domainkey.DOMAIN: v=DKIM1, k=rsa and the SubjectPublicKeyInfo in base64, or k=ed25519 and the 32-byte public key (RFC 8463 4.2). A DNS TXT string holds 255 bytes: a longer record is published as several strings, which a resolver joins."
        (returns STRING "The record's text")
        (example "(Dkim record (list 'ed25519 (first (Bytes of-hex \"9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60\"))))" "\"v=DKIM1; k=ed25519; p=11qYAYKxCrfVS/7TyWQHOg7hcvPapiMlrwIaaPcHURo=\""))
      (%dkim-alg key)
      (if (eq? (first key) (lit rsa))
        (Str8 append "v=DKIM1; k=rsa; p=" (%dkim-b64 (%dkim-spki (first (rest key)) (first (rest (rest key))))))
        (Str8 append "v=DKIM1; k=ed25519; p=" (%dkim-b64 (Bytes region (Ed25519 public (first (rest key))) 0 32)))))))

(doc (provide mail/dkim Dkim)
  "DKIM (RFC 6376): (Dkim sign text opts) answers the DKIM-Signature field for a message, (Dkim verify text record) checks one against a key record, and (Dkim record key) writes the TXT record a domain publishes. Relaxed/relaxed canonicalisation; rsa-sha256 and ed25519-sha256."
  (example "(Dkim record (list 'ed25519 (first (Bytes of-hex \"9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60\"))))" "\"v=DKIM1; k=ed25519; p=11qYAYKxCrfVS/7TyWQHOg7hcvPapiMlrwIaaPcHURo=\""))

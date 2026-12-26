# Dkim sign: the DKIM-Signature field
# @weight 2

Dkim sign answers the field to put before a message's others. The cases sign
with an RSA key openssl makes, which x signs with in well under a second; one
signs with RFC 8032 7.1 test 1's Ed25519 seed, whose record is RFC 8463 A.2's.

## the fixture

### an RSA key from openssl, read as X509 private-key reads it

```x
(import mail/dkim)
(import mail/message)
(import x/sys/proc)
(import x/sys/posix)
(import x/sys/file)
(import x/net/x509)
(def %dk-pem (Str8 append "/tmp/x-lib-mail-dkim-" (%number->str (Sys getpid)) ".pem"))
(Proc run! (list "/bin/sh" "-c" (Str8 append "openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out " %dk-pem " 2>/dev/null")))
(def %dk-key (X509 private-key (File read-all %dk-pem)))
(File unlink %dk-pem)
(def %dk-rec (Dkim record %dk-key))
(def %dk-opts (list (pair 'domain "example.org") (pair 'selector "mail") (pair 'key %dk-key)))
(first %dk-key)
```
---
    'rsa

## sign

### an RSA signature checks under the key's record, and not after the body changes

```x
(def msg "From: ann@example.org\r\nSubject: hello\r\n\r\nHi.\r\n")
(def field (Dkim sign msg %dk-opts))
(list (Str8 starts? "DKIM-Signature: v=1; a=rsa-sha256;" field)
      (Dkim verify (Str8 append field msg) %dk-rec)
      (Dkim verify (Str8 append field "From: ann@example.org\r\nSubject: hello\r\n\r\nHo.\r\n") %dk-rec))
```
---
    (#t #t #f)

### an Ed25519 signature checks under RFC 8463 A.2's record for the seed

```x
(import x/codec/bytes)
(def key (list 'ed25519 (first (Bytes of-hex "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60"))))
(def msg "From: Ann <ann@example.org>\r\nTo: bob@example.net\r\nSubject: hello\r\n\r\nHi Bob.\r\n")
(def field (Dkim sign msg (list (pair 'domain "example.org") (pair 'selector "mail") (pair 'key key))))
(list (Str8 starts? "DKIM-Signature: v=1; a=ed25519-sha256;" field)
      (Dkim verify (Str8 append field msg) "v=DKIM1; k=ed25519; p=11qYAYKxCrfVS/7TyWQHOg7hcvPapiMlrwIaaPcHURo="))
```
---
    (#t #t)

### the field's tags: the algorithm, domain, selector, time, the fields present and From and Subject again

```x
(def msg "From: Ann <ann@example.org>\r\nTo: bob@example.net\r\nSubject: hello\r\n\r\nHi Bob.\r\n")
(def field (Dkim sign msg (List append %dk-opts (list (pair 'time 1700000000)))))
(def v (Message field (Message parse (Str8 append field "\r\n")) "DKIM-Signature"))
(List filter (fn (_ t) (not (or (Str8 starts? "bh=" t) (Str8 starts? "b=" t))))
  (List map (fn (_ t) (Str8 trim t)) (Str8 split ";" v)))
```
---
    ("v=1" "a=rsa-sha256" "c=relaxed/relaxed" "d=example.org" "q=dns/txt" "s=mail" "t=1700000000" "h=from:to:subject:from:subject")

### the headers named are signed in their order, lower case; i= when an identity is given

```x
(def field (Dkim sign "From: ann@example.org\r\nSubject: hi\r\n\r\nhi\r\n"
             (List append %dk-opts (list (pair 'headers (list "Subject" "From")) (pair 'identity "@example.org")))))
(def v (Message field (Message parse (Str8 append field "\r\n")) "DKIM-Signature"))
(List filter (fn (_ t) (or (Str8 starts? "h=" t) (Str8 starts? "i=" t)))
  (List map (fn (_ t) (Str8 trim t)) (Str8 split ";" v)))
```
---
    ("i=@example.org" "h=subject:from")

### every line of the field is at most 78 bytes, folded before a space

```x
(def field (Dkim sign "From: ann@example.org\r\n\r\nhi\r\n" %dk-opts))
(def lines (List filter (fn (_ l) (not (Str8 =? l ""))) (Str8 split "\r\n" field)))
(list (List all? (fn (_ l) (<= (Str8 length l) 78)) lines)
      (List all? (fn (_ l) (Str8 starts? " " l)) (rest lines))
      (Str8 ends? "\r\n" field))
```
---
    (#t #t #t)

### whitespace and case changes in signed fields still check; a second From does not

```x
(def field (Dkim sign "From: Ann <ann@example.org>\r\nSubject: a  long subject\r\n\r\nhi\r\n" %dk-opts))
(list (Dkim verify (Str8 append field "FROM:Ann   <ann@example.org>\r\nSubject: a long\r\n\tsubject  \r\n\r\nhi\r\n") %dk-rec)
      (Dkim verify (Str8 append field "From: Ann <ann@example.org>\r\nFrom: Eve <eve@example.com>\r\nSubject: a  long subject\r\n\r\nhi\r\n") %dk-rec))
```
---
    (#t #f)

### a missing selector is refused

```x
(guard (e (list (Err label e) (Err text e)))
  (Dkim sign "From: a@b.org\r\n\r\n" (list (pair 'domain "b.org") (pair 'key (list 'ed25519 "x")))))
```
---
    ('value "Dkim: sign needs domain, selector and key")

# Imap: the client and the server over a socket
# @weight 15
# @timeout-scale 4

The server runs in a child on a loopback port, over a Maildir store made for
the case; the client runs here. Under TLS the key is an RSA one openssl makes
for the run. A message's KEY is shown without its UIDVALIDITY, which comes
from the clock.

## the fixture

### a key for the run, and a server for each session

```x
(import mail/imap)
(import mail/maildir)
(import mail/message)
(import x/sys/socket)
(import x/sys/posix)
(import x/sys/proc)
(import x/sys/file)
(import x/net/tls13)
(def %iw-dir (Str8 append "/tmp/x-lib-mail-imap-" (%number->str (Sys getpid))))
(Proc run! (list "/bin/sh" "-c"
  (Str8 append "mkdir -p " %iw-dir " && cd " %iw-dir
    " && openssl req -x509 -newkey rsa:2048 -nodes -keyout rsa.key -out rsa.crt -days 1 -subj /CN=localhost >/dev/null 2>&1"
    " && cat rsa.key rsa.crt > rsa.pem")))
; the engines built once, before any child is forked
(Tls13 ready!)
(def %iw-pem (File read-all (Str8 append %iw-dir "/rsa.pem")))
; the store of the session running, for a client that changes it
(def %iw-last (Vector make 1 ()))
; one session: the server in a child with OPTS over a fresh store, CLIENT here
; with the port; answers what CLIENT answered, or the error's label and text
(def %iw-one
  (fn (_ opts client)
    (def root (%spec-root))
    (obj-set! %iw-last 1 root)
    (Maildir create! root (list "INBOX"))
    (File write-all (Str8 append root "/cur/1.a.h:2,S") "From: ann@example.org\nSubject: one\n\nfirst\n")
    (File write-all (Str8 append root "/new/2.b.h") "From: bo@example.org\nSubject: two\n\nsecond\n")
    (def l (Socket tcp-listen-on "127.0.0.1" 0))
    (def port (Socket local-port l))
    (def pid (Sys fork))
    (when (= pid 0)
      (do (guard (e ())
            (let ((fd (Socket accept l)))
              (Socket close l)
              (Imap serve (Wire socket fd)
                (List append opts
                  (list (pair 'auth (fn (_ u p) (if (Str8 =? u "ann") (Str8 =? p "pw") #f)))
                        (pair 'store (fn (_ u) root)))))
              (Socket close fd)))
          (Sys exit 0)))
    (Socket close l)
    (def result (guard (e (list (Err label e) (Err text e))) (client port)))
    (Sys wait pid)
    (%spec-rm root)
    result))
; an entry's KEY without its UIDVALIDITY, and its INFO's subject alone
(def %iw-entry
  (fn (_ e)
    (def k (first e))
    (list (str-byte-sub k (int+ (Str8 index-of "." k) 1) (int- (str-byte-len k) (int+ (Str8 index-of "." k) 1)))
          (first (rest e)) (first (rest (rest e)))
          (rest (Assoc find 'subject (first (rest (rest (rest e)))))))))
(Str8 starts? "-----BEGIN" %iw-pem)
```
---
    #t

## in the clear

### login, folders, messages, read, flag!, create!, append, move!, search

```x
(%iw-one (list (list 'auth-in-clear))
  (fn (_ port)
    (def c (Imap connect "127.0.0.1" port))
    (Imap login c "ann" "pw")
    (def inbox (list "INBOX"))
    (def es (Imap messages c inbox))
    (def body (Message body (Message parse (Imap read c inbox (first es)))))
    (Imap flag! c inbox (first (rest es)) (list 'seen 'flagged))
    (Imap create! c (list "Sent"))
    (Imap append c (list "Sent") "Subject: three\n\nthird\n" (list 'seen))
    (Imap move! c inbox (first es) (list "Sent"))
    (def r (list (List map %iw-entry es) body
                 (Imap folders c)
                 (List map %iw-entry (Imap messages c inbox))
                 (List map %iw-entry (Imap messages c (list "Sent")))
                 (List length (Imap search c (list "Sent") "SUBJECT three"))))
    (Imap logout c)
    r))
```
---
    ((("1" #f ('seen) "one") ("2" #f () "two")) "first\r\n" (("INBOX") ("Sent")) (("2" #f ('flagged 'seen) "two")) (("1" #f ('seen) "three") ("2" #f ('seen) "one")) 1)

### a folder named outside ASCII goes as UTF-8 under IMAP4rev2

```x
(%iw-one (list (list 'auth-in-clear))
  (fn (_ port)
    (def c (Imap connect "127.0.0.1" port))
    (Imap login c "ann" "pw")
    (Imap create! c (list "Café"))
    (Imap append c (list "Café") "Subject: au lait\n\nhot\n")
    (def r (list (Imap rev2? c) (Imap folders c)
                 (List map %iw-entry (Imap messages c (list "Café")))
                 (Maildir folders (obj-ref %iw-last 1))))
    (Imap logout c)
    r))
```
---
    (#t (("INBOX") ("Café")) (("1" #f () "au lait")) (("INBOX") ("Café")))

### LOGINDISABLED in the clear without 'auth-in-clear

```x
(%iw-one ()
  (fn (_ port)
    (def c (Imap connect "127.0.0.1" port))
    (def r (Imap capabilities c))
    (Imap logout c)
    r))
```
---
    ("IMAP4REV1" "IMAP4REV2" "LITERAL+" "SASL-IR" "ENABLE" "IDLE" "UIDPLUS" "MOVE" "UNSELECT" "NAMESPACE" "CHILDREN" "ESEARCH" "SEARCHRES" "LIST-EXTENDED" "LIST-STATUS" "SPECIAL-USE" "BINARY" "STATUS=SIZE" "LOGINDISABLED")

## STARTTLS

### STARTTLS, then LOGIN, which is offered only under it

```x
(%iw-one (list (pair 'pem %iw-pem))
  (fn (_ port)
    (def c (Imap connect "127.0.0.1" port))
    (def before (Imap capabilities c))
    (def after (Imap starttls c (list 'insecure)))
    (Imap login c "ann" "pw")
    (def r (list before after (Wire tls? (Imap wire c)) (List map %iw-entry (Imap messages c (list "INBOX")))))
    (Imap logout c)
    r))
```
---
    (("IMAP4REV1" "IMAP4REV2" "LITERAL+" "SASL-IR" "ENABLE" "IDLE" "UIDPLUS" "MOVE" "UNSELECT" "NAMESPACE" "CHILDREN" "ESEARCH" "SEARCHRES" "LIST-EXTENDED" "LIST-STATUS" "SPECIAL-USE" "BINARY" "STATUS=SIZE" "STARTTLS" "LOGINDISABLED") ("IMAP4REV1" "IMAP4REV2" "LITERAL+" "SASL-IR" "ENABLE" "IDLE" "UIDPLUS" "MOVE" "UNSELECT" "NAMESPACE" "CHILDREN" "ESEARCH" "SEARCHRES" "LIST-EXTENDED" "LIST-STATUS" "SPECIAL-USE" "BINARY" "STATUS=SIZE" "AUTH=PLAIN") #t (("1" #f ('seen) "one") ("2" #f () "two")))

## IDLE

### IDLE tells of a message delivered while it waits, at the check interval

```x
(%iw-one (list (list 'auth-in-clear) (pair 'idle-check 100))
  (fn (_ port)
    (def w (Wire socket (Socket tcp-connect (Socket resolve "127.0.0.1") port)))
    ; the lines to the one tagged tag
    (def upto
      (fn (_ tag)
        (let go ((acc ()))
          (let ((l (Wire read-line w)))
            (if (if (null? l) #t (Str8 starts? (Str8 append tag " ") l)) (List reverse (pair l acc)) (go (pair l acc)))))))
    (Wire read-line w)
    (Wire write-line w "a LOGIN ann pw")
    (upto "a")
    (Wire write-line w "b SELECT INBOX")
    (upto "b")
    (Wire write-line w "c IDLE")
    (def plus (Wire read-line w))
    (File write-all (Str8 append (obj-ref %iw-last 1) "/new/3.c.h") "Subject: three\n\nthird\n")
    (def told (Wire read-line w))
    (Wire write-line w "DONE")
    (def done (upto "c"))
    (Wire write-line w "d LOGOUT")
    (upto "d")
    (Wire close w)
    (list plus told done)))
```
---
    ("+ idling" "* 3 EXISTS" ("c OK IDLE terminated"))

## the end

### the key's directory removed

```x
(Proc run! (list "/bin/sh" "-c" (Str8 append "rm -rf " %iw-dir)))
(File exists? %iw-dir)
```
---
    #f

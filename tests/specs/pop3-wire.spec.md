# Pop3: the client and the server over a socket
# @weight 15
# @timeout-scale 4

The server runs in a child on a loopback port, over a Maildir store kept
for the case; the client runs here. Under TLS the key is an RSA one openssl
makes for the run. A UIDL is shown without its UIDVALIDITY, which comes from
the clock.

## the fixture

### a key for the run, and a server for each session

```x
(import mail/pop3)
(import mail/maildir)
(import x/sys/socket)
(import x/sys/posix)
(import x/sys/proc)
(import x/sys/file)
(import x/net/tls13)
(def %pw-dir (Str8 append "/tmp/x-lib-mail-pop3-" (%number->str (Sys getpid))))
(Proc run! (list "/bin/sh" "-c"
  (Str8 append "mkdir -p " %pw-dir " && cd " %pw-dir
    " && openssl req -x509 -newkey rsa:2048 -nodes -keyout rsa.key -out rsa.crt -days 1 -subj /CN=localhost >/dev/null 2>&1"
    " && cat rsa.key rsa.crt > rsa.pem")))
; the engines built once, before any child is forked
(Tls13 ready!)
(def %pw-pem (File read-all (Str8 append %pw-dir "/rsa.pem")))
; a store with two messages
(def %pw-store
  (fn (_)
    (def root (%spec-root))
    (Maildir create! root (list "INBOX"))
    (File write-all (Str8 append root "/cur/1.a.h:2,S") "From: ann@example.org\nSubject: one\n\nfirst\n")
    (File write-all (Str8 append root "/new/2.b.h") "From: bo@example.org\nSubject: two\n\n.second\n")
    root))
; one session: the server in a child with OPTS over ROOT, under TLS from the
; start with TLS?; CLIENT here with the port; answers what CLIENT answered,
; or the error's label and text
(def %pw-one
  (fn (_ root opts tls? client)
    (def l (Socket tcp-listen-on "127.0.0.1" 0))
    (def port (Socket local-port l))
    (def pid (Sys fork))
    (when (= pid 0)
      (do (guard (e ())
            (let ((fd (Socket accept l)))
              (Socket close l)
              (def w (Wire socket fd))
              (when tls? (Wire tls-accept w %pw-pem))
              (Pop3 serve w
                (List append opts
                  (list (pair 'auth (fn (_ u p) (if (Str8 =? u "ann") (Str8 =? p "pw") #f)))
                        (pair 'store (fn (_ u) root)))))
              (Socket close fd)))
          (Sys exit 0)))
    (Socket close l)
    (def result (guard (e (list (Err label e) (Err text e))) (client port)))
    (Sys wait pid)
    result))
; UIDLs without the UIDVALIDITY before the dot
(def %pw-uids (fn (_ l) (List map (fn (_ p) (pair (first p) (let ((u (rest p))) (str-byte-sub u (int+ (Str8 index-of "." u) 1) (int- (str-byte-len u) (int+ (Str8 index-of "." u) 1)))))) l)))
(Str8 starts? "-----BEGIN" %pw-pem)
```
---
    #t

## in the clear

### login, stat, list, uids, retr, top, delete!, quit; a second session sees the deletion and the same UIDL

```x
(def root (%pw-store))
(def r
  (list
    (%pw-one root (list (list 'auth-in-clear)) #f
      (fn (_ port)
        (def c (Pop3 connect "127.0.0.1" port))
        (Pop3 capabilities c)
        (Pop3 login c "ann" "pw")
        (def r (list (Pop3 stat c) (Pop3 list c) (%pw-uids (Pop3 uids c)) (Pop3 retr c 2) (Pop3 top c 1 0) (Pop3 delete! c 1)))
        (Pop3 quit c)
        r))
    (%pw-one root (list (list 'auth-in-clear)) #f
      (fn (_ port)
        (def c (Pop3 connect "127.0.0.1" port))
        (Pop3 login c "ann" "pw")
        (def r (list (Pop3 stat c) (%pw-uids (Pop3 uids c))))
        (Pop3 quit c)
        r))
    (List map first (Maildir entries root (list "INBOX")))))
(%spec-rm root)
r
```
---
    (((2 . 93) ((1 . 46) (2 . 47)) ((1 . "1") (2 . "2")) "From: bo@example.org\r\nSubject: two\r\n\r\n.second\r\n" "From: ann@example.org\r\nSubject: one\r\n\r\n" #t) ((1 . 47) ((1 . "2"))) ("2.b.h"))

## TLS

### STLS, then the logins, which are offered only under it

```x
(def root (%pw-store))
(def r
  (%pw-one root (list (pair 'pem %pw-pem)) #f
    (fn (_ port)
      (def c (Pop3 connect "127.0.0.1" port))
      (def before (Pop3 capabilities c))
      (def after (Pop3 stls c (list 'insecure)))
      (Pop3 login c "ann" "pw")
      (def r (list before after (Pop3 tls? c) (Pop3 stat c)))
      (Pop3 quit c)
      r)))
(%spec-rm root)
r
```
---
    ((("TOP") ("UIDL") ("PIPELINING") ("STLS")) (("TOP") ("UIDL") ("PIPELINING") ("USER") ("SASL" "PLAIN")) #t (2 . 93))

### TLS from the start, as on port 995

```x
(def root (%pw-store))
(def r
  (%pw-one root () #t
    (fn (_ port)
      (def c (Pop3 connect "127.0.0.1" port (list 'tls) (list 'insecure)))
      (def caps (Pop3 capabilities c))
      (Pop3 login c "ann" "pw")
      (def r (list caps (Pop3 tls? c) (Pop3 stat c)))
      (Pop3 quit c)
      r)))
(%spec-rm root)
r
```
---
    ((("TOP") ("UIDL") ("PIPELINING") ("USER") ("SASL" "PLAIN")) #t (2 . 93))

## the end

### the key's directory removed

```x
(Proc run! (list "/bin/sh" "-c" (Str8 append "rm -rf " %pw-dir)))
(File exists? %pw-dir)
```
---
    #f

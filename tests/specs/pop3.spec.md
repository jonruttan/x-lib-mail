# Pop3: the server and the client on a script wire
# @weight 2

Each server case plays a client's lines to the server on a script wire and
shows the server's lines, the greeting left out. The UIDVALIDITY in a UIDL
comes from the clock, so it reads V. The client cases play a server's lines
and show what the client wrote and answered.

## the fixture

### a maildrop with three messages, one with a line that starts with a dot

```x
(import mail/pop3)
(import mail/maildir)
(import mail/wire)
(import x/sys/file)
(def %ps-text
  (lit ("From: ann@example.org\nSubject: one\n\nfirst\n"
        "From: bo@example.org\nSubject: two\n\n.dot\nline two\nline three\n"
        "From: cy@example.org\nSubject: three\n\nthird\n")))
(def %ps-store
  (fn (_)
    (def root (%spec-root))
    (Maildir create! root (list "INBOX"))
    (File write-all (Str8 append root "/cur/1.a.h:2,S") (first %ps-text))
    (File write-all (Str8 append root "/cur/2.b.h:2,") (first (rest %ps-text)))
    (File write-all (Str8 append root "/new/3.c.h") (first (rest (rest %ps-text))))
    root))
(def %ps-opts
  (fn (_ root more)
    (List append
      (list (pair 'auth (fn (_ u p) (if (str=? u "ann") (str=? p "pw") #f)))
            (pair 'store (fn (_ u) root)))
      more)))
; s with the digits after "UIDVALIDITY" read as V: a UIDL is V.UID
(def %ps-mask
  (fn (_ s)
    (let go ((l (Str8 split " " s)) (acc ()))
      (if (null? l) (Str8 join " " (List reverse acc))
        (let ((w (first l)))
          (def dot (Str8 index-of "." w))
          (go (rest l)
              (pair (if (if (null? dot) #f (if (int< 5 dot) (Str8 includes? (str-byte-sub w 0 1) "0123456789") #f))
                      (Str8 append "V" (str-byte-sub w dot (int- (str-byte-len w) dot)))
                      w)
                    acc)))))))
; the server's lines for the client's, the greeting left out
(def %ps-session
  (fn (_ root more lines)
    (def in (Str8 join "" (List map (fn (_ l) (Str8 append l "\r\n")) lines)))
    (def out (Wire output (Pop3 serve (Wire script in) (%ps-opts root more))))
    (List map %ps-mask (rest (List init (Str8 split "\r\n" out))))))
(def %ps-run
  (fn (_ more lines)
    (def root (%ps-store))
    (def r (%ps-session root more lines))
    (%spec-rm root)
    r))
(%ps-mask "+OK 1 1764400000.2")
```
---
    "+OK 1 V.2"

## the server

### CAPA, then USER and PASS; STAT and LIST count CRLF line ends; LIST and UIDL of one; UIDL is UIDVALIDITY.UID

```x
(%ps-run (list (list 'auth-in-clear)) (list "CAPA" "USER ann" "PASS pw" "STAT" "LIST" "LIST 2" "LIST 9" "UIDL" "UIDL 3" "CAPA" "QUIT"))
```
---
    ("+OK Capability list follows" "TOP" "UIDL" "PIPELINING" "USER" "SASL PLAIN" "." "+OK send PASS" "+OK maildrop locked and ready" "+OK 3 159" "+OK" "1 46" "2 66" "3 47" "." "+OK 2 66" "-ERR no such message" "+OK" "1 V.1" "2 V.2" "3 V.3" "." "+OK 3 V.3" "+OK Capability list follows" "TOP" "UIDL" "PIPELINING" "USER" "SASL PLAIN" "." "+OK POP3 server signing off")

### RETR with a dot put before a dotted line; TOP of one line, of none, past the end; TOP or RETR of no message

```x
(%ps-run (list (list 'auth-in-clear)) (list "USER ann" "PASS pw" "RETR 2" "TOP 2 1" "TOP 1 0" "TOP 2 99" "TOP 2" "RETR x" "RETR 0" "QUIT"))
```
---
    ("+OK send PASS" "+OK maildrop locked and ready" "+OK 66 octets" "From: bo@example.org" "Subject: two" "" "..dot" "line two" "line three" "." "+OK top of message follows" "From: bo@example.org" "Subject: two" "" "..dot" "." "+OK top of message follows" "From: ann@example.org" "Subject: one" "" "." "+OK top of message follows" "From: bo@example.org" "Subject: two" "" "..dot" "line two" "line three" "." "-ERR TOP takes a message and a number of lines" "-ERR no such message" "-ERR no such message" "+OK POP3 server signing off")

### DELE marks, RSET unmarks, QUIT removes; numbers fixed for the session; a UIDL kept across sessions; no QUIT, no removal

```x
(def root (%ps-store))
(def r (list (%ps-session root (list (list 'auth-in-clear)) (list "USER ann" "PASS pw" "DELE 1" "DELE 1" "RETR 1" "LIST" "STAT" "RSET" "STAT" "DELE 2" "QUIT"))
             (List map first (Maildir entries root (list "INBOX")))
             (%ps-session root (list (list 'auth-in-clear)) (list "USER ann" "PASS pw" "UIDL" "DELE 1" "QUIT"))
             (%ps-session root (list (list 'auth-in-clear)) (list "AUTH PLAIN AGFubgBwdw==" "UIDL"))
             (List map first (Maildir entries root (list "INBOX")))))
(%spec-rm root)
r
```
---
    (("+OK send PASS" "+OK maildrop locked and ready" "+OK message deleted" "-ERR no such message" "-ERR no such message" "+OK" "2 66" "3 47" "." "+OK 2 113" "+OK" "+OK 3 159" "+OK message deleted" "+OK POP3 server signing off") ("1.a.h" "3.c.h") ("+OK send PASS" "+OK maildrop locked and ready" "+OK" "1 V.1" "2 V.3" "." "+OK message deleted" "+OK POP3 server signing off") ("+OK maildrop locked and ready" "+OK" "1 V.3" ".") ("3.c.h"))

### logins only under TLS or with 'auth-in-clear, STLS offered before TLS; PASS right after USER; AUTH PLAIN by continuation, cancel and refusal; commands out of state

```x
(list (%ps-run () (list "CAPA" "USER ann" "STAT" "QUIT"))
      (%ps-run (list (pair 'pem "x")) (list "CAPA" "USER ann" "QUIT"))
      (%ps-run (list (list 'auth-in-clear)) (list "STAT" "PASS pw" "USER bob" "PASS pw" "USER ann" "PASS no" "USER ann" "NOOP" "PASS pw" "AUTH PLAIN" "AGFubgBwdw==" "AUTH PLAIN" "STLS" "USER ann" "QUIT"))
      (%ps-run (list (list 'auth-in-clear)) (list "AUTH PLAIN" "*" "AUTH CRAM-MD5" "AUTH PLAIN !!" "AUTH PLAIN =" "AUTH PLAIN AGFubgBwdw==" "NOOP" "QUIT")))
```
---
    (("+OK Capability list follows" "TOP" "UIDL" "PIPELINING" "." "-ERR Logins are not offered" "-ERR Not valid in the AUTHORIZATION state" "+OK POP3 server signing off") ("+OK Capability list follows" "TOP" "UIDL" "PIPELINING" "STLS" "." "-ERR Use STLS first" "+OK POP3 server signing off") ("-ERR Not valid in the AUTHORIZATION state" "-ERR USER first" "+OK send PASS" "-ERR invalid user name or password" "+OK send PASS" "-ERR invalid user name or password" "+OK send PASS" "-ERR Not valid in the AUTHORIZATION state" "-ERR USER first" "+ " "+OK maildrop locked and ready" "-ERR Not valid in the TRANSACTION state" "-ERR Not valid in the TRANSACTION state" "-ERR Not valid in the TRANSACTION state" "+OK POP3 server signing off") ("+ " "-ERR AUTH cancelled" "-ERR unknown SASL mechanism" "-ERR cannot decode the credentials" "-ERR cannot decode the credentials" "+OK maildrop locked and ready" "+OK" "+OK POP3 server signing off"))

## the client

### capabilities, login by USER and PASS, stat, list, uids, retr with the dot taken off, delete!, a -ERR as a label 'io, quit

```x
(def w (Wire script "+OK POP3 ready\r\n+OK cap\r\nTOP\r\nUSER\r\nUIDL\r\n.\r\n+OK\r\n+OK\r\n+OK 2 63\r\n+OK\r\n1 40\r\n2 23\r\n.\r\n+OK\r\n1 V.1\r\n2 V.2\r\n.\r\n+OK 23 octets\r\nSubject: x\r\n\r\n..dot\r\n.\r\n+OK\r\n-ERR no such message\r\n+OK\r\n"))
(def c (Pop3 client w))
(def caps (Pop3 capabilities c))
(Pop3 login c "ann" "pw")
(def r (list caps (Pop3 stat c) (Pop3 list c) (Pop3 uids c) (Pop3 retr c 2) (Pop3 delete! c 1)
             (guard (e (list (Err label e) (Err text e))) (Pop3 delete! c 9))
             (Pop3 quit c)))
(list r (Str8 split "\r\n" (Wire output w)))
```
---
    (((("TOP") ("USER") ("UIDL")) (2 . 63) ((1 . 40) (2 . 23)) ((1 . "V.1") (2 . "V.2")) "Subject: x\r\n\r\n.dot\r\n" #t ('io "Pop3: DELE: -ERR no such message") ()) ("CAPA" "USER ann" "PASS pw" "STAT" "LIST" "UIDL" "RETR 2" "DELE 1" "DELE 9" "QUIT" ""))

### login by AUTH PLAIN where SASL names it; a -ERR greeting; a reply that does not parse; no CAPA

```x
(def w (Wire script "+OK ready\r\n+OK cap\r\nSASL PLAIN\r\n.\r\n+OK\r\n"))
(def c (Pop3 client w))
(Pop3 capabilities c)
(Pop3 login c "ann" "pw")
(list (Str8 split "\r\n" (Wire output w))
      (guard (e (list (Err label e) (Err text e))) (Pop3 client (Wire script "-ERR busy\r\n")))
      (guard (e (list (Err label e) (Err text e))) (Pop3 stat (Pop3 client (Wire script "+OK\r\n+OK many\r\n"))))
      (Pop3 capabilities (Pop3 client (Wire script "+OK\r\n-ERR no CAPA\r\n"))))
```
---
    (("CAPA" "AUTH PLAIN AGFubgBwdw==" "") ('io "Pop3: the greeting: -ERR busy") ('io "Pop3: STAT: a reply without a count and a size") ())

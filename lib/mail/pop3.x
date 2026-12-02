; pop3.x -- Pop3: the Post Office Protocol, version 3 (RFC 1939), client and
; server.
;
; Both sides talk over a mail/wire wire: a socket, TLS on a socket, or a
; script that runs either side with no network.  CAPA (RFC 2449) names what a
; server offers; STLS (RFC 2595) turns a socket's wire into a TLS one in
; place; AUTH (RFC 5034) takes SASL PLAIN.
;
; A reply is (OK? . TEXT): OK? #t for +OK, TEXT what follows it.  A
; multi-line reply's lines end at a line holding a dot alone, and a line that
; starts with a dot has another put before it.  A reply that is not what a
; step wants raises a label 'io with the reply as its data.
;
; The server serves a user's Maildir INBOX, the one maildrop POP3 has, one
; session a call, as Smtp serve does.  A message's number is its place in UID
; order when the maildrop opens and stays its number to the session's end; its
; size counts its text with CRLF line ends (RFC 1939 11); its UIDL is
; UIDVALIDITY.UID from Maildir uids!, the UIDs the IMAP server gives, which
; persist across sessions as RFC 1939 7 asks.  DELE marks a message; QUIT from
; TRANSACTION removes the marked ones, and a session that ends any other way
; removes none (RFC 1939 6).
(module mail/pop3)

(import x/core/doors char->int int+ int- int< int= obj-ref obj-set! str-byte-len str-byte-ref str-byte-sub)
(import x/type/vector)
(import x/type/assoc)
(import x/sys/socket)
(import x/codec/base64)
(import x/codec/bytes)
(import mail/message)
(import mail/maildir)
(import mail/wire)

(def %io (fn (_ what data) (Err raise (lit io) (Str8 append "Pop3: " what) data)))

(def %opt (fn (_ key opts) (let ((p (Assoc find key opts))) (if (null? p) () (rest p)))))

(def %flag? (fn (_ key opts) (List any? (fn (_ o) (if (pair? o) (eq? (first o) key) #f)) opts)))

(def %nth (fn (_ l i) (if (null? l) () (if (int= i 0) (first l) (%nth (rest l) (int- i 1))))))

(def %words (fn (_ s) (List filter (fn (_ x) (int< 0 (str-byte-len x))) (Str8 split " " s))))

(def %after (fn (_ s n) (if (int< n (str-byte-len s)) (str-byte-sub s n (int- (str-byte-len s) n)) "")))

; Text as lines ended with CRLF, a dot put before a line that starts with one,
; then the line holding a dot alone: a multi-line reply's body (RFC 1939 3).
(def %stuffed
  (fn (_ lines)
    (def out (Bytes writer))
    (List for-each (fn (_ l) (do (when (Str8 starts? "." l) (Bytes put out ".")) (Bytes put out l) (Bytes put out "\r\n"))) lines)
    (Bytes put out ".\r\n")
    (let ((r (Bytes written out))) (str-byte-sub (first r) 0 (Bytes length r)))))

; A text's lines, its line ends LF or CRLF, no last empty line for a text that
; ends with one.
(def %lines-of
  (fn (_ text)
    (def lines (Str8 split "\n" (Str8 replace "\r\n" "\n" text)))
    (if (if (pair? lines) (Str8 =? (List last lines) "") #f) (List init lines) lines)))

; Lines joined, each ended with CRLF.
(def %crlf-text (fn (_ lines) (Str8 join "" (List map (fn (_ l) (Str8 append l "\r\n")) lines))))

; --- replies

; A reply line as (OK? . TEXT), or a label 'io.
(def %status
  (fn (_ line)
    (match
      ((null? line) (%io "the connection closed before a reply" ()))
      ((Str8 starts? "+OK" line) (pair #t (Str8 trim (%after line 3))))
      ((Str8 starts? "-ERR" line) (pair #f (Str8 trim (%after line 4))))
      (#t (%io "a reply that is neither +OK nor -ERR" line)))))

(def %expect
  (fn (_ reply what)
    (unless (first reply) (%io (Str8 append what ": -ERR " (rest reply)) reply))
    reply))

; A multi-line reply's lines, up to the dot alone, one dot taken off a line
; that starts with one.
(def %body
  (fn (_ w)
    (let go ((acc ()))
      (let ((line (Wire read-line w)))
        (match
          ((null? line) (%io "the connection closed in a multi-line reply" ()))
          ((Str8 =? line ".") (List reverse acc))
          ((Str8 starts? "." line) (go (pair (%after line 1) acc)))
          (#t (go (pair line acc))))))))

; --- the client
;
; A client session is a vector: 1 the wire, 2 the capabilities CAPA named,
; each (TAG . PARAMS) with TAG in upper case, or nil before CAPA.

(def %session
  (fn (_ w)
    (def s (Vector make 2 0))
    (obj-set! s 1 w)
    (obj-set! s 2 ())
    s))

(def %ask
  (fn (_ s line)
    (Wire write-line (obj-ref s 1) line)
    (%status (Wire read-line (obj-ref s 1)))))

; A command whose reply is multi-line on +OK: its lines, or a label 'io.
(def %ask-lines
  (fn (_ s line what)
    (%expect (%ask s line) what)
    (%body (obj-ref s 1))))

; A number from a reply, or a label 'io.
(def %int
  (fn (_ s what)
    (def n (guard (_ ()) (%str->number s)))
    (unless (number? n) (%io (Str8 append what ": not a number") s))
    n))

; "N VALUE" lines as (N . VALUE), VALUE through the function.
(def %pairs
  (fn (_ lines f what)
    (List map
      (fn (_ l)
        (def w (%words l))
        (unless (int= (List length w) 2) (%io (Str8 append what ": a line not N VALUE") l))
        (pair (%int (first w) what) (f (first (rest w)))))
      lines)))

; AUTH PLAIN's credential: NUL, the user, NUL, the password, in base64.
(def %plain
  (fn (_ user password)
    (def b (Bytes writer))
    (Bytes put-u8 b 0)
    (Bytes put b user)
    (Bytes put-u8 b 0)
    (Bytes put b password)
    (def r (Base64 encode-region (Bytes written b)))
    (str-byte-sub (first r) (first (rest r)) (first (rest (rest r))))))

(def %tls-opts
  (fn (_ host opts)
    (def name (%opt (lit host) opts))
    (List append
      (if (null? name) (if (null? host) () (list (pair (lit host) host))) (list (pair (lit host) name)))
      (if (%flag? (lit insecure) opts) (list (list (lit insecure))) ()))))

; --- the server

; AUTH PLAIN's credential decoded: (USER . PASSWORD), or nil.
(def %unplain
  (fn (_ b64)
    (def r (guard (_ ()) (Base64 decode-region b64)))
    (if (null? r) ()
      (let ((n (Bytes length r)))
        (def nul (fn (self i) (match ((int= i n) ()) ((int= (Bytes ref r i) 0) i) (#t (self (int+ i 1))))))
        (def a (nul 0))
        (def b (if (null? a) () (nul (int+ a 1))))
        (if (null? b) ()
          (pair (str-byte-sub (first r) (int+ a 1) (int- b (int+ a 1)))
                (str-byte-sub (first r) (int+ b 1) (int- n (int+ b 1)))))))))

; One server session's state: a vector of 1 the wire, 2 the options, 3 the
; user once logged in, 4 the name USER gave, waiting for PASS, 5 the
; maildrop's root, 6 the messages, 7 #t at QUIT, 8 the maildrop's UIDVALIDITY.
; A message is a vector of 1 its entry, 2 its UID, 3 its size, 4 #t once
; DELE marked it.
(def %state
  (fn (_ w opts)
    (def st (Vector make 8 0))
    (obj-set! st 1 w)
    (obj-set! st 2 opts)
    (obj-set! st 3 ())
    (obj-set! st 4 ())
    (obj-set! st 5 ())
    (obj-set! st 6 ())
    (obj-set! st 7 #f)
    (obj-set! st 8 "")
    st))

(def %inbox (list "INBOX"))

(def %ok (fn (_ st text) (Wire write-line (obj-ref st 1) (if (Str8 =? text "") "+OK" (Str8 append "+OK " text)))))

(def %err (fn (_ st text) (Wire write-line (obj-ref st 1) (Str8 append "-ERR " text))))

(def %tls-offered? (fn (_ st) (if (null? (%opt (lit pem) (obj-ref st 2))) #f (not (Wire tls? (obj-ref st 1))))))

; #t when USER, PASS and AUTH PLAIN are offered: under TLS, or in the clear
; with ('auth-in-clear) (RFC 2595 2.3, RFC 5034 4).
(def %login-offered?
  (fn (_ st)
    (if (null? (%opt (lit auth) (obj-ref st 2))) #f
      (if (Wire tls? (obj-ref st 1)) #t (%flag? (lit auth-in-clear) (obj-ref st 2))))))

(def %capa
  (fn (_ st)
    (%ok st "Capability list follows")
    (Wire write (obj-ref st 1)
      (%stuffed
        (List filter str?
          (list "TOP" "UIDL" "PIPELINING"
                (if (%login-offered? st) "USER" ())
                (if (%login-offered? st) "SASL PLAIN" ())
                (if (if (null? (obj-ref st 3)) (%tls-offered? st) #f) "STLS" ())))))))

; One message's size: its text with CRLF line ends.
(def %size (fn (_ text) (str-byte-len (%crlf-text (%lines-of text)))))

; Open the user's maildrop: the messages in UID order, numbered from 1.
(def %open!
  (fn (_ st user)
    (def root ((%opt (lit store) (obj-ref st 2)) user))
    (def u (Maildir uids! root %inbox))
    (def keyed (%nth u 2))
    (def msgs
      (List filter (fn (_ m) (not (null? m)))
        (List map
          (fn (_ e)
            (def found (List find (fn (_ p) (str=? (rest p) (first e))) keyed))
            (if (null? found) ()
              (let ((m (Vector make 4 0)))
                (obj-set! m 1 e)
                (obj-set! m 2 (first found))
                (obj-set! m 3 (%size (Maildir read root %inbox e)))
                (obj-set! m 4 #f)
                m)))
          (Maildir entries root %inbox))))
    (obj-set! st 5 root)
    (obj-set! st 8 (first u))
    (obj-set! st 6 (List sort (fn (_ a b) (int< (obj-ref a 2) (obj-ref b 2))) msgs))
    (obj-set! st 3 user)
    (Heap collect)))

; Log the user in, or say why not.
(def %login!
  (fn (_ st user password)
    (match
      (((%opt (lit auth) (obj-ref st 2)) user password)
        (if (guard (_ #f) (do (%open! st user) #t))
          (%ok st "maildrop locked and ready")
          (%err st "unable to open the maildrop")))
      (#t (%err st "invalid user name or password")))))

(def %auth
  (fn (_ st arg)
    (def words (%words arg))
    (def mech (if (null? words) "" (Str8 upcase (first words))))
    (def ir (if (if (pair? words) (pair? (rest words)) #f) (first (rest words)) ()))
    (def resp
      (match
        ((not (Str8 =? mech "PLAIN")) (lit unknown))
        ((null? ir) (do (Wire write-line (obj-ref st 1) "+ ") (Wire read-line (obj-ref st 1))))
        ((Str8 =? ir "=") "")
        (#t ir)))
    (match
      ((eq? resp (lit unknown)) (%err st "unknown SASL mechanism"))
      ((if (null? resp) #t (Str8 =? resp "*")) (%err st "AUTH cancelled"))
      (#t (let ((creds (%unplain resp)))
            (if (null? creds) (%err st "cannot decode the credentials") (%login! st (first creds) (rest creds))))))))

(def %stls
  (fn (_ st)
    (if (%tls-offered? st)
      (do (%ok st "Begin TLS negotiation")
          (Wire tls-accept (obj-ref st 1) (%opt (lit pem) (obj-ref st 2)))
          (obj-set! st 4 ()))
      (%err st "STLS not offered"))))

(def %authorization
  (fn (_ st verb arg)
    (def waiting (obj-ref st 4))
    (obj-set! st 4 ())
    (match
      ((Str8 =? verb "CAPA") (%capa st))
      ((Str8 =? verb "STLS") (%stls st))
      ((Str8 =? verb "QUIT") (do (%ok st "POP3 server signing off") (obj-set! st 7 #t)))
      ((if (Str8 =? verb "USER") #t (if (Str8 =? verb "PASS") #t (Str8 =? verb "AUTH")))
        (match
          ((not (%login-offered? st)) (%err st (if (%tls-offered? st) "Use STLS first" "Logins are not offered")))
          ((Str8 =? verb "AUTH") (%auth st arg))
          ((Str8 =? verb "USER")
            (if (Str8 =? arg "") (%err st "USER takes a name") (do (obj-set! st 4 arg) (%ok st "send PASS"))))
          ((null? waiting) (%err st "USER first"))
          (#t (%login! st waiting arg))))
      (#t (%err st "Not valid in the AUTHORIZATION state")))))

; The message a decimal argument names, not marked by DELE, or nil.
(def %message
  (fn (_ st s)
    (def n (if (if (str? s) (int< 0 (str-byte-len s)) #f) (guard (_ ()) (%str->number s)) ()))
    (def msgs (obj-ref st 6))
    (if (if (number? n) (if (int< 0 n) (not (int< (List length msgs) n)) #f) #f)
      (let ((m (%nth msgs (int- n 1)))) (if (obj-ref m 4) () m))
      ())))

(def %live (fn (_ st) (List filter (fn (_ m) (not (obj-ref m 4))) (obj-ref st 6))))

(def %numbered
  (fn (_ st)
    (let go ((l (obj-ref st 6)) (n 1) (acc ()))
      (if (null? l) (List reverse acc)
        (go (rest l) (int+ n 1) (if (obj-ref (first l) 4) acc (pair (pair n (first l)) acc)))))))

(def %uidl-of (fn (_ st m) (Str8 str (obj-ref st 8) "." (obj-ref m 2))))

(def %text (fn (_ st m) (Maildir read (obj-ref st 5) %inbox (obj-ref m 1))))

; LIST or UIDL: one message's line, or every live message's.
(def %listing
  (fn (_ st arg value)
    (if (Str8 =? arg "")
      (do (%ok st "")
          (Wire write (obj-ref st 1) (%stuffed (List map (fn (_ p) (Str8 str (first p) " " (value (rest p)))) (%numbered st)))))
      (let ((m (%message st arg)))
        (if (null? m) (%err st "no such message") (%ok st (Str8 str (%str->number arg) " " (value m))))))))

(def %top
  (fn (_ st arg)
    (def w (%words arg))
    (def m (if (pair? w) (%message st (first w)) ()))
    (def n (if (if (pair? w) (pair? (rest w)) #f) (guard (_ ()) (%str->number (first (rest w)))) ()))
    (match
      ((null? m) (%err st "no such message"))
      ((if (number? n) (int< n 0) #t) (%err st "TOP takes a message and a number of lines"))
      (#t (let ((lines (%lines-of (%text st m))))
            (def head (let go ((l lines) (acc ())) (if (if (null? l) #t (Str8 =? (first l) "")) (pair (List reverse acc) l) (go (rest l) (pair (first l) acc)))))
            (def body (if (null? (rest head)) () (rest (rest head))))
            (def kept (let go ((l body) (k n) (acc ())) (if (if (null? l) #t (int= k 0)) (List reverse acc) (go (rest l) (int- k 1) (pair (first l) acc)))))
            (%ok st "top of message follows")
            (Wire write (obj-ref st 1) (%stuffed (List append (first head) (if (null? (rest head)) () (pair "" kept))))))))))

; QUIT from TRANSACTION: the UPDATE state, the marked messages removed.
(def %update!
  (fn (_ st)
    (def failed
      (List filter (fn (_ m) (not (guard (_ #f) (do (Maildir delete! (obj-ref st 5) %inbox (obj-ref m 1)) #t))))
        (List filter (fn (_ m) (obj-ref m 4)) (obj-ref st 6))))
    (obj-set! st 7 #t)
    (if (null? failed) (%ok st "POP3 server signing off") (%err st "some deleted messages not removed"))))

(def %transaction
  (fn (_ st verb arg)
    (match
      ((Str8 =? verb "STAT")
        (let ((live (%live st))) (%ok st (Str8 str (List length live) " " (List fold (fn (_ n m) (int+ n (obj-ref m 3))) 0 live)))))
      ((Str8 =? verb "LIST") (%listing st arg (fn (_ m) (obj-ref m 3))))
      ((Str8 =? verb "UIDL") (%listing st arg (fn (_ m) (%uidl-of st m))))
      ((Str8 =? verb "RETR")
        (let ((m (%message st arg)))
          (if (null? m) (%err st "no such message")
            (do (%ok st (Str8 str (obj-ref m 3) " octets"))
                (Wire write (obj-ref st 1) (%stuffed (%lines-of (%text st m))))
                (Heap collect)))))
      ((Str8 =? verb "TOP") (%top st arg))
      ((Str8 =? verb "DELE")
        (let ((m (%message st arg)))
          (if (null? m) (%err st "no such message") (do (obj-set! m 4 #t) (%ok st "message deleted")))))
      ((Str8 =? verb "RSET") (do (List for-each (fn (_ m) (obj-set! m 4 #f)) (obj-ref st 6)) (%ok st "")))
      ((Str8 =? verb "NOOP") (%ok st ""))
      ((Str8 =? verb "CAPA") (%capa st))
      ((Str8 =? verb "QUIT") (%update! st))
      (#t (%err st "Not valid in the TRANSACTION state")))))

(def %serve-line
  (fn (_ st line)
    (def sp (Str8 index-of " " line))
    (def verb (Str8 upcase (if (null? sp) line (str-byte-sub line 0 sp))))
    (def arg (if (null? sp) "" (%after line (int+ sp 1))))
    (if (null? (obj-ref st 3)) (%authorization st verb arg) (%transaction st verb (Str8 trim arg)))))

(def-class Pop3 ()
  (doc "POP3 (RFC 1939) over a wire: a socket, TLS on a socket, or a script. The client logs in and reads, lists and deletes messages; the server runs one session over a user's Maildir INBOX."
    (example "(Wire output (Pop3 serve (Wire script \"QUIT\\r\\n\") ()))" "\"+OK POP3 server ready\\r\\n+OK POP3 server signing off\\r\\n\"")
    (see client connect login stat list uids retr top delete! serve))
  (static
    ; --- the client
    (method client (self (param w VECTOR "A wire to a server"))
      (doc "A client session on the wire, once the server's +OK greeting is read; a -ERR greeting raises a label 'io."
        (returns VECTOR "A session")
        (example "(Wire output (Pop3 wire (Pop3 client (Wire script \"+OK hi\\r\\n\"))))" "\"\""))
      (%expect (%status (Wire read-line w)) "the greeting")
      (%session w))

    (method connect (self (param host STRING "A host name or dotted quad")
                          (param port INTEGER "Usually 110, or 995 for TLS from the start")
                          . (param opts ALIST "('tls) for TLS from the start; (host . NAME), the name TLS checks; ('insecure) to skip that check"))
      (doc "A client session to host:port, under TLS from the start with ('tls), once the greeting is read. A failure raises a label 'io."
        (returns VECTOR "A session")
        (sample "(Pop3 connect \"127.0.0.1\" 110)" "a session"))
      (def w (Wire socket (Socket tcp-connect (Socket resolve host) port)))
      (when (%flag? (lit tls) opts) (Wire tls-connect w (%tls-opts host opts)))
      (self client w))

    (method wire (self (param s VECTOR "A client session"))
      (doc "The session's wire: for Wire output on a script, or Wire tls?."
        (returns VECTOR "A wire")
        (example "(Wire output (Pop3 wire (Pop3 client (Wire script \"+OK\\r\\n\"))))" "\"\""))
      (obj-ref s 1))

    (method command (self (param s VECTOR "A client session") (param line STRING "A command line, without its line end"))
      (doc "Send one command and answer its first reply line as (OK? . TEXT); a multi-line reply's body is left to read."
        (returns LIST "(OK? . TEXT)")
        (example "(Pop3 command (Pop3 client (Wire script \"+OK\\r\\n-ERR no\\r\\n\")) \"NOOP\")" "(#f . \"no\")"))
      (%ask s line))

    (method capabilities (self (param s VECTOR "A client session"))
      (doc "CAPA (RFC 2449): what the server offers, each (TAG . PARAMS), TAG in upper case. A server without CAPA answers nil."
        (returns LIST "(TAG . PARAMS) pairs")
        (example "(Pop3 capabilities (Pop3 client (Wire script \"+OK\\r\\n+OK\\r\\nuidl\\r\\nSASL PLAIN\\r\\n.\\r\\n\")))" "((\"UIDL\") (\"SASL\" \"PLAIN\"))"))
      (def r (%ask s "CAPA"))
      (def caps
        (if (first r)
          (List filter pair? (List map (fn (_ l) (let ((w (%words l))) (if (null? w) () (pair (Str8 upcase (first w)) (rest w))))) (%body (obj-ref s 1))))
          ()))
      (obj-set! s 2 caps)
      caps)

    (method tls? (self (param s VECTOR "A client session"))
      (doc "#t when the session is under TLS."
        (returns BOOL "#t under TLS")
        (example "(Pop3 tls? (Pop3 client (Wire script \"+OK\\r\\n\")))" "#f"))
      (Wire tls? (obj-ref s 1)))

    (method stls (self (param s VECTOR "A client session before login")
                       . (param opts ALIST "(host . NAME), the name TLS checks; ('insecure) to skip that check"))
      (doc "STLS (RFC 2595 4): the session under TLS, then CAPA again, since what was named before TLS is not kept. A server that refuses raises a label 'io. Answers the capabilities named under TLS."
        (returns LIST "(TAG . PARAMS) pairs")
        (sample "(Pop3 stls s (list 'insecure))" "the capabilities under TLS"))
      (%expect (%ask s "STLS") "STLS")
      (Wire tls-connect (obj-ref s 1) (%tls-opts () opts))
      (self capabilities s))

    (method login (self (param s VECTOR "A client session")
                        (param user STRING "The user name")
                        (param password STRING "The password"))
      (doc "Log in: AUTH PLAIN (RFC 5034) where CAPA named SASL PLAIN, else USER and PASS. A refusal raises a label 'io."
        (returns ANY "#t")
        (example "(Pop3 login (Pop3 client (Wire script \"+OK\\r\\n+OK\\r\\n+OK\\r\\n\")) \"u\" \"p\")" "#t"))
      (def sasl (let ((p (Assoc find "SASL" (obj-ref s 2)))) (if (null? p) () (rest p))))
      (if (List any? (fn (_ m) (Str8 ci=? m "PLAIN")) sasl)
        (%expect (%ask s (Str8 append "AUTH PLAIN " (%plain user password))) "AUTH PLAIN")
        (do (%expect (%ask s (Str8 append "USER " user)) "USER")
            (%expect (%ask s (Str8 append "PASS " password)) "PASS")))
      #t)

    (method stat (self (param s VECTOR "A client session after login"))
      (doc "STAT: (COUNT . OCTETS), the messages not marked for deletion and their size."
        (returns LIST "(COUNT . OCTETS)")
        (example "(Pop3 stat (Pop3 client (Wire script \"+OK\\r\\n+OK 2 320\\r\\n\")))" "(2 . 320)"))
      (def w (%words (rest (%expect (%ask s "STAT") "STAT"))))
      (when (int< (List length w) 2) (%io "STAT: a reply without a count and a size" w))
      (pair (%int (first w) "STAT") (%int (first (rest w)) "STAT")))

    (method list (self (param s VECTOR "A client session after login"))
      (doc "LIST: each message not marked for deletion as (NUMBER . OCTETS)."
        (returns LIST "(NUMBER . OCTETS) pairs")
        (example "(Pop3 list (Pop3 client (Wire script \"+OK\\r\\n+OK\\r\\n1 120\\r\\n2 200\\r\\n.\\r\\n\")))" "((1 . 120) (2 . 200))"))
      (%pairs (%ask-lines s "LIST" "LIST") (fn (_ v) (%int v "LIST")) "LIST"))

    (method uids (self (param s VECTOR "A client session after login"))
      (doc "UIDL: each message not marked for deletion as (NUMBER . UNIQUE-ID), an id that stays the message's across sessions."
        (returns LIST "(NUMBER . STRING) pairs")
        (example "(Pop3 uids (Pop3 client (Wire script \"+OK\\r\\n+OK\\r\\n1 whqtswO00WBw418f9t5JxYwZ\\r\\n.\\r\\n\")))" "((1 . \"whqtswO00WBw418f9t5JxYwZ\"))"))
      (%pairs (%ask-lines s "UIDL" "UIDL") (fn (_ v) v) "UIDL"))

    (method retr (self (param s VECTOR "A client session after login") (param n INTEGER "A message number"))
      (doc "RETR: the message's text, its lines ended with CRLF, the dots put before lines taken off."
        (returns STRING "The message")
        (example "(Pop3 retr (Pop3 client (Wire script \"+OK\\r\\n+OK\\r\\nSubject: hi\\r\\n\\r\\n..dot\\r\\n.\\r\\n\")) 1)" "\"Subject: hi\\r\\n\\r\\n.dot\\r\\n\""))
      (%crlf-text (%ask-lines s (Str8 str "RETR " n) "RETR")))

    (method top (self (param s VECTOR "A client session after login") (param n INTEGER "A message number") (param lines INTEGER "How many body lines"))
      (doc "TOP: the message's header, the blank line, and its first lines of body, ended with CRLF."
        (returns STRING "The header and the lines")
        (example "(Pop3 top (Pop3 client (Wire script \"+OK\\r\\n+OK\\r\\nSubject: hi\\r\\n\\r\\none\\r\\n.\\r\\n\")) 1 1)" "\"Subject: hi\\r\\n\\r\\none\\r\\n\""))
      (%crlf-text (%ask-lines s (Str8 str "TOP " n " " lines) "TOP")))

    (method delete! (self (param s VECTOR "A client session after login") (param n INTEGER "A message number"))
      (doc "DELE: mark the message; the server removes it at quit, and reset unmarks it."
        (returns ANY "#t")
        (example "(Pop3 delete! (Pop3 client (Wire script \"+OK\\r\\n+OK\\r\\n\")) 1)" "#t"))
      (%expect (%ask s (Str8 str "DELE " n)) "DELE")
      #t)

    (method reset (self (param s VECTOR "A client session after login"))
      (doc "RSET: every mark delete! made taken off."
        (returns ANY "#t")
        (example "(Pop3 reset (Pop3 client (Wire script \"+OK\\r\\n+OK\\r\\n\")))" "#t"))
      (%expect (%ask s "RSET") "RSET")
      #t)

    (method quit (self (param s VECTOR "A client session"))
      (doc "QUIT, which removes the marked messages after login, then the wire closed. A server that could not remove them all raises a label 'io, the wire closed first."
        (returns ANY "nil")
        (example "(null? (Pop3 quit (Pop3 client (Wire script \"+OK\\r\\n+OK\\r\\n\"))))" "#t"))
      (def r (guard (_ (pair #t "")) (%ask s "QUIT")))
      (Wire close (obj-ref s 1))
      (%expect r "QUIT")
      ())

    ; --- the server
    (method serve (self (param w VECTOR "A wire to a client")
                        (param opts ALIST "(auth . FN); (store . FN); (pem . TEXT); ('auth-in-clear)"))
      (doc "One server session on the wire: the greeting, then commands to QUIT or the wire's end. (auth . (fn (_ user password))) says whether a password is right, and turns on USER, PASS and AUTH PLAIN, offered under TLS only unless ('auth-in-clear). (store . (fn (_ user))) answers the user's Maildir root; its INBOX is the maildrop. (pem . TEXT), a key and its certificates, turns on STLS. Only QUIT after login removes the messages DELE marked. Answers the wire, not closed."
        (returns VECTOR "The wire")
        (example "(Wire output (Pop3 serve (Wire script \"CAPA\\r\\nQUIT\\r\\n\") ()))" "\"+OK POP3 server ready\\r\\n+OK Capability list follows\\r\\nTOP\\r\\nUIDL\\r\\nPIPELINING\\r\\n.\\r\\n+OK POP3 server signing off\\r\\n\""))
      (def st (%state w opts))
      (%ok st "POP3 server ready")
      (let go ()
        (unless (obj-ref st 7)
          (let ((line (guard (_ ()) (Wire read-line w))))
            (unless (null? line)
              ; x collects only when asked: each command's garbage goes here
              (do (%serve-line st line) (Heap collect) (go))))))
      w)))

(doc (provide mail/pop3 Pop3)
  "POP3 (RFC 1939) client and server, with CAPA (RFC 2449), STLS (RFC 2595) and AUTH PLAIN (RFC 5034), over a socket, TLS, or a script for tests."
  (example "(Wire output (Pop3 serve (Wire script \"QUIT\\r\\n\") ()))" "\"+OK POP3 server ready\\r\\n+OK POP3 server signing off\\r\\n\""))

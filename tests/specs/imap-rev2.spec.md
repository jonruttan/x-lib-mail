# Imap serve under IMAP4rev2
# @weight 2

Each case plays a client's lines to the server on a script wire, as in
imap-server.spec.md, mostly after ENABLE IMAP4rev2. UIDVALIDITY values come
from the clock, so they read V. The store has a Sent folder given \Sent, and
Lists/x-lang under a Lists that is not a folder.

## the fixture

### a store with three messages and two more folders, and a session over it

```x
(import mail/imap)
(import mail/maildir)
(import mail/wire)
(import x/sys/file)
(def %is-text
  (lit ("From: Ann <ann@example.org>\nTo: bo@example.org\nSubject: Hello\nMessage-ID: <1@example.org>\nDate: Fri, 27 Nov 2026 10:00:00 +0000\n\nhi there\n"
        "From: bo@example.org\nTo: ann@example.org\nSubject: Re: Hello\nContent-Type: multipart/mixed; boundary=b\n\n--b\nContent-Type: text/plain\n\nsee this\n--b\nContent-Type: application/octet-stream\nContent-Transfer-Encoding: base64\n\nAAEC\n--b--\n"
        "From: cy@example.org\nSubject: Late\n\nlong body text\n")))
(def %is-store
  (fn (_)
    (def root (%spec-root))
    (Maildir create! root (list "INBOX"))
    (Maildir create! root (list "Archive"))
    (Maildir create! root (list "Sent"))
    (Maildir create! root (list "Lists" "x-lang"))
    (File write-all (Str8 append root "/cur/1.a.h:2,S") (first %is-text))
    (File write-all (Str8 append root "/cur/2.b.h:2,") (first (rest %is-text)))
    (File write-all (Str8 append root "/new/3.c.h") (first (rest (rest %is-text))))
    root))
(def %is-opts
  (fn (_ root)
    (list (pair 'auth (fn (_ u p) (if (str=? u "ann") (str=? p "pw") #f)))
          (pair 'store (fn (_ u) root))
          (pair 'special-use (list (pair (list "Sent") "\\Sent")))
          (list 'auth-in-clear))))
; s with the digits after each of words read as V
(def %is-mask
  (fn (_ s)
    (List fold
      (fn (_ s word)
        (let go ((s s) (from 0))
          (def at (Str8 index-of word (str-byte-sub s from (int- (str-byte-len s) from))))
          (if (null? at) s
            (let ((i (int+ from (int+ at (str-byte-len word)))))
              (def j (let skip ((j i)) (if (if (int< j (str-byte-len s)) (Str8 includes? (str-byte-sub s j 1) "0123456789") #f) (skip (int+ j 1)) j)))
              (go (Str8 str (str-byte-sub s 0 i) "V" (str-byte-sub s j (int- (str-byte-len s) j))) (int+ i 1))))))
      s (list "UIDVALIDITY " "COPYUID " "APPENDUID "))))
; the server's lines for the client's, the greeting left out
(def %is-session
  (fn (_ root lines)
    (def in (Str8 join "" (List map (fn (_ l) (Str8 append l "\r\n")) lines)))
    (def out (%is-mask (Wire output (Imap serve (Wire script in) (%is-opts root)))))
    (rest (List init (Str8 split "\r\n" out)))))
(def %is-run
  (fn (_ lines)
    (def root (%is-store))
    (def r (%is-session root lines))
    (%spec-rm root)
    r))
(%is-mask "a [UIDVALIDITY 123] b [COPYUID 9 1 2]")
```
---
    "a [UIDVALIDITY V] b [COPYUID V 1 2]"

## IMAP4rev2

### ENABLE once, then ENABLED alone; SELECT with LIST and no RECENT or UNSEEN; no \Recent; [CLOSED] before the next folder

```x
(%is-run (list "a LOGIN ann pw" "b ENABLE IMAP4rev2" "c ENABLE IMAP4rev2" "d SELECT INBOX" "e FETCH 3 FLAGS" "f EXAMINE Archive" "g LOGOUT"))
```
---
    ("a OK [CAPABILITY IMAP4rev1 IMAP4rev2 LITERAL+ SASL-IR ENABLE IDLE UIDPLUS MOVE UNSELECT NAMESPACE CHILDREN ESEARCH SEARCHRES LIST-EXTENDED LIST-STATUS SPECIAL-USE BINARY STATUS=SIZE] Logged in" "* ENABLED IMAP4rev2" "b OK ENABLE completed" "* ENABLED" "c OK ENABLE completed" "* FLAGS (\\Answered \\Flagged \\Deleted \\Seen \\Draft $Forwarded)" "* 3 EXISTS" "* LIST () \"/\" \"INBOX\"" "* OK [UIDVALIDITY V] UIDs valid" "* OK [UIDNEXT 4] Predicted next UID" "* OK [PERMANENTFLAGS (\\Answered \\Flagged \\Deleted \\Seen \\Draft $Forwarded)] Flags kept" "d OK [READ-WRITE] SELECT completed" "* 3 FETCH (FLAGS ())" "e OK FETCH completed" "* OK [CLOSED] The folder before is closed" "* FLAGS (\\Answered \\Flagged \\Deleted \\Seen \\Draft $Forwarded)" "* 0 EXISTS" "* LIST () \"/\" \"Archive\"" "* OK [UIDVALIDITY V] UIDs valid" "* OK [UIDNEXT 1] Predicted next UID" "* OK [PERMANENTFLAGS ()] Read-only" "f OK [READ-ONLY] EXAMINE completed" "* BYE Logging out" "g OK LOGOUT completed")

## SEARCH

### ESEARCH: ALL by default, UID, MIN MAX COUNT, SAVE alone answers nothing, $ in FETCH and SEARCH, no match, a RETURN option unknown

```x
(%is-run (list "a LOGIN ann pw" "b ENABLE IMAP4rev2" "c SELECT INBOX" "d SEARCH UNSEEN" "e UID SEARCH ALL" "f SEARCH RETURN (MIN MAX COUNT) ALL" "g SEARCH RETURN (SAVE) FROM bo" "h FETCH $ UID" "i SEARCH SUBJECT nothing-here" "j UID SEARCH RETURN (COUNT ALL) $" "k SEARCH RETURN (FROB) ALL" "l LOGOUT"))
```
---
    ("a OK [CAPABILITY IMAP4rev1 IMAP4rev2 LITERAL+ SASL-IR ENABLE IDLE UIDPLUS MOVE UNSELECT NAMESPACE CHILDREN ESEARCH SEARCHRES LIST-EXTENDED LIST-STATUS SPECIAL-USE BINARY STATUS=SIZE] Logged in" "* ENABLED IMAP4rev2" "b OK ENABLE completed" "* FLAGS (\\Answered \\Flagged \\Deleted \\Seen \\Draft $Forwarded)" "* 3 EXISTS" "* LIST () \"/\" \"INBOX\"" "* OK [UIDVALIDITY V] UIDs valid" "* OK [UIDNEXT 4] Predicted next UID" "* OK [PERMANENTFLAGS (\\Answered \\Flagged \\Deleted \\Seen \\Draft $Forwarded)] Flags kept" "c OK [READ-WRITE] SELECT completed" "* ESEARCH (TAG \"d\") ALL 2:3" "d OK SEARCH completed" "* ESEARCH (TAG \"e\") UID ALL 1:3" "e OK UID SEARCH completed" "* ESEARCH (TAG \"f\") MIN 1 MAX 3 COUNT 3" "f OK SEARCH completed" "g OK SEARCH completed" "* 2 FETCH (UID 2)" "h OK FETCH completed" "* ESEARCH (TAG \"i\")" "i OK SEARCH completed" "* ESEARCH (TAG \"j\") UID COUNT 1 ALL 2" "j OK UID SEARCH completed" "k BAD RETURN takes MIN, MAX, ALL, COUNT and SAVE" "* BYE Logging out" "l OK LOGOUT completed")

### IMAP4rev1: RETURN gives ESEARCH, a plain SEARCH gives SEARCH; LIST gives \Noselect, not \NonExistent

```x
(%is-run (list "a LOGIN ann pw" "b SELECT INBOX" "c SEARCH RETURN (ALL) 1:*" "d SEARCH ALL" "e LIST \"\" *" "f LOGOUT"))
```
---
    ("a OK [CAPABILITY IMAP4rev1 IMAP4rev2 LITERAL+ SASL-IR ENABLE IDLE UIDPLUS MOVE UNSELECT NAMESPACE CHILDREN ESEARCH SEARCHRES LIST-EXTENDED LIST-STATUS SPECIAL-USE BINARY STATUS=SIZE] Logged in" "* FLAGS (\\Answered \\Flagged \\Deleted \\Seen \\Draft $Forwarded)" "* 3 EXISTS" "* 1 RECENT" "* OK [UNSEEN 2] First unseen" "* OK [UIDVALIDITY V] UIDs valid" "* OK [UIDNEXT 4] Predicted next UID" "* OK [PERMANENTFLAGS (\\Answered \\Flagged \\Deleted \\Seen \\Draft $Forwarded)] Flags kept" "b OK [READ-WRITE] SELECT completed" "* ESEARCH (TAG \"c\") ALL 1:3" "c OK SEARCH completed" "* SEARCH 1 2 3" "d OK SEARCH completed" "* LIST (\\HasNoChildren) \"/\" \"INBOX\"" "* LIST (\\HasNoChildren) \"/\" \"Archive\"" "* LIST (\\Noselect \\HasChildren) \"/\" \"Lists\"" "* LIST (\\HasNoChildren) \"/\" \"Lists/x-lang\"" "* LIST (\\HasNoChildren \\Sent) \"/\" \"Sent\"" "e OK LIST completed" "* BYE Logging out" "f OK LOGOUT completed")

## LIST

### LIST-EXTENDED: \NonExistent, CHILDINFO under RECURSIVEMATCH, SPECIAL-USE, LIST-STATUS, RECURSIVEMATCH alone BAD, LIST "" ""

```x
(%is-run (list "a LOGIN ann pw" "b ENABLE IMAP4rev2" "c LIST \"\" *" "d LIST (SUBSCRIBED RECURSIVEMATCH) \"\" %" "e LIST (SPECIAL-USE) \"\" *" "f LIST \"\" (INBOX Sent) RETURN (STATUS (MESSAGES UNSEEN SIZE DELETED))" "g LIST (RECURSIVEMATCH) \"\" *" "h LIST (SUBSCRIBED) \"\" *" "i LIST \"\" \"\"" "j LOGOUT"))
```
---
    ("a OK [CAPABILITY IMAP4rev1 IMAP4rev2 LITERAL+ SASL-IR ENABLE IDLE UIDPLUS MOVE UNSELECT NAMESPACE CHILDREN ESEARCH SEARCHRES LIST-EXTENDED LIST-STATUS SPECIAL-USE BINARY STATUS=SIZE] Logged in" "* ENABLED IMAP4rev2" "b OK ENABLE completed" "* LIST (\\HasNoChildren) \"/\" \"INBOX\"" "* LIST (\\HasNoChildren) \"/\" \"Archive\"" "* LIST (\\NonExistent \\HasChildren) \"/\" \"Lists\"" "* LIST (\\HasNoChildren) \"/\" \"Lists/x-lang\"" "* LIST (\\HasNoChildren \\Sent) \"/\" \"Sent\"" "c OK LIST completed" "* LIST (\\HasNoChildren \\Subscribed) \"/\" \"INBOX\"" "* LIST (\\HasNoChildren \\Subscribed) \"/\" \"Archive\"" "* LIST (\\NonExistent \\HasChildren) \"/\" \"Lists\" (\"CHILDINFO\" (\"SUBSCRIBED\"))" "* LIST (\\HasNoChildren \\Subscribed \\Sent) \"/\" \"Sent\"" "d OK LIST completed" "* LIST (\\HasNoChildren \\Sent) \"/\" \"Sent\"" "e OK LIST completed" "* LIST (\\HasNoChildren) \"/\" \"INBOX\"" "* STATUS \"INBOX\" (MESSAGES 3 UNSEEN 2 SIZE 446 DELETED 0)" "* LIST (\\HasNoChildren \\Sent) \"/\" \"Sent\"" "* STATUS \"Sent\" (MESSAGES 0 UNSEEN 0 SIZE 0 DELETED 0)" "f OK LIST completed" "g BAD RECURSIVEMATCH needs another selection option" "* LIST (\\HasNoChildren \\Subscribed) \"/\" \"INBOX\"" "* LIST (\\HasNoChildren \\Subscribed) \"/\" \"Archive\"" "* LIST (\\HasNoChildren \\Subscribed) \"/\" \"Lists/x-lang\"" "* LIST (\\HasNoChildren \\Subscribed \\Sent) \"/\" \"Sent\"" "h OK LIST completed" "* LIST (\\Noselect) \"/\" \"\"" "i OK LIST completed" "* BYE Logging out" "j OK LOGOUT completed")

## STATUS and BINARY

### STATUS SIZE and DELETED in the order asked; BINARY.SIZE, BINARY.PEEK and a partial; a missing part; BINARY sets \Seen; TEXT is no BINARY section

```x
(%is-run (list "a LOGIN ann pw" "b STATUS INBOX (MESSAGES SIZE DELETED UNSEEN)" "c SELECT INBOX" "d FETCH 2 (BINARY.SIZE[2] BINARY.PEEK[1])" "e FETCH 1 (BINARY.SIZE[] BINARY.PEEK[1]<0.4>)" "f FETCH 2 BINARY.PEEK[1.2]" "g FETCH 2 BINARY[1]" "h FETCH 2 BINARY.PEEK[TEXT]" "i LOGOUT"))
```
---
    ("a OK [CAPABILITY IMAP4rev1 IMAP4rev2 LITERAL+ SASL-IR ENABLE IDLE UIDPLUS MOVE UNSELECT NAMESPACE CHILDREN ESEARCH SEARCHRES LIST-EXTENDED LIST-STATUS SPECIAL-USE BINARY STATUS=SIZE] Logged in" "* STATUS \"INBOX\" (MESSAGES 3 SIZE 446 DELETED 0 UNSEEN 2)" "b OK STATUS completed" "* FLAGS (\\Answered \\Flagged \\Deleted \\Seen \\Draft $Forwarded)" "* 3 EXISTS" "* 1 RECENT" "* OK [UNSEEN 2] First unseen" "* OK [UIDVALIDITY V] UIDs valid" "* OK [UIDNEXT 4] Predicted next UID" "* OK [PERMANENTFLAGS (\\Answered \\Flagged \\Deleted \\Seen \\Draft $Forwarded)] Flags kept" "c OK [READ-WRITE] SELECT completed" "* 2 FETCH (BINARY.SIZE[2] 3 BINARY[1] \"see this\")" "d OK FETCH completed" "* 1 FETCH (BINARY.SIZE[] 145 BINARY[1]<0> \"hi t\")" "e OK FETCH completed" "f NO [NONEXISTENT] No such part" "* 2 FETCH (BINARY[1] \"see this\" FLAGS (\\Seen))" "g OK FETCH completed" "h BAD a BINARY section is part numbers" "* BYE Logging out" "i OK LOGOUT completed")

## DELETE and RENAME

### INBOX is not deleted; RENAME of a subfolder, onto a folder there, of one not there, onto INBOX; RENAME of INBOX moves its messages

```x
(%is-run (list "a LOGIN ann pw" "b ENABLE IMAP4rev2" "c DELETE INBOX" "d DELETE Nowhere" "e RENAME Lists/x-lang Old/x" "f RENAME Archive Sent" "g RENAME Archive Kept" "h RENAME Nowhere Else" "i RENAME Kept INBOX" "j DELETE Kept" "k RENAME INBOX Saved" "l STATUS Saved (MESSAGES)" "m STATUS INBOX (MESSAGES)" "n LIST \"\" *" "o LOGOUT"))
```
---
    ("a OK [CAPABILITY IMAP4rev1 IMAP4rev2 LITERAL+ SASL-IR ENABLE IDLE UIDPLUS MOVE UNSELECT NAMESPACE CHILDREN ESEARCH SEARCHRES LIST-EXTENDED LIST-STATUS SPECIAL-USE BINARY STATUS=SIZE] Logged in" "* ENABLED IMAP4rev2" "b OK ENABLE completed" "c NO [CANNOT] INBOX cannot be deleted" "d NO [NONEXISTENT] No folder by that name" "e OK RENAME completed" "f NO [ALREADYEXISTS] The folder is there" "g OK RENAME completed" "h NO [NONEXISTENT] No folder by that name" "i NO [CANNOT] Nothing is renamed onto INBOX" "j OK DELETE completed" "k OK RENAME completed" "* STATUS \"Saved\" (MESSAGES 3)" "l OK STATUS completed" "* STATUS \"INBOX\" (MESSAGES 0)" "m OK STATUS completed" "* LIST (\\HasNoChildren) \"/\" \"INBOX\"" "* LIST (\\NonExistent \\HasChildren) \"/\" \"Old\"" "* LIST (\\HasNoChildren) \"/\" \"Old/x\"" "* LIST (\\HasNoChildren) \"/\" \"Saved\"" "* LIST (\\HasNoChildren \\Sent) \"/\" \"Sent\"" "n OK LIST completed" "* BYE Logging out" "o OK LOGOUT completed")

## IDLE and literal8

### IDLE ends at DONE and at nothing else; APPEND takes a literal8

```x
(%is-run (list "a LOGIN ann pw" "b SELECT INBOX" "c IDLE" "DONE" "d IDLE" "nope" "e APPEND Archive ~{6}" "A: 1" "" "f STATUS Archive (MESSAGES)" "g LOGOUT"))
```
---
    ("a OK [CAPABILITY IMAP4rev1 IMAP4rev2 LITERAL+ SASL-IR ENABLE IDLE UIDPLUS MOVE UNSELECT NAMESPACE CHILDREN ESEARCH SEARCHRES LIST-EXTENDED LIST-STATUS SPECIAL-USE BINARY STATUS=SIZE] Logged in" "* FLAGS (\\Answered \\Flagged \\Deleted \\Seen \\Draft $Forwarded)" "* 3 EXISTS" "* 1 RECENT" "* OK [UNSEEN 2] First unseen" "* OK [UIDVALIDITY V] UIDs valid" "* OK [UIDNEXT 4] Predicted next UID" "* OK [PERMANENTFLAGS (\\Answered \\Flagged \\Deleted \\Seen \\Draft $Forwarded)] Flags kept" "b OK [READ-WRITE] SELECT completed" "+ idling" "c OK IDLE terminated" "+ idling" "d BAD IDLE ends with DONE" "+ Ready for literal data" "e OK [APPENDUID V 1] APPEND completed" "* STATUS \"Archive\" (MESSAGES 1)" "f OK STATUS completed" "* BYE Logging out" "g OK LOGOUT completed")

## names

### a name outside ASCII as UTF-8 under IMAP4rev2 and modified UTF-7 under IMAP4rev1, the store's name decoded

```x
(def root (%is-store))
(def r (list (%is-session root (list "a LOGIN ann pw" "b ENABLE IMAP4rev2" "c CREATE \"Café\"" "d LIST \"\" Caf*" "e LOGOUT"))
             (%is-session root (list "a LOGIN ann pw" "b LIST \"\" Caf*" "c SELECT Caf&AOk-" "d LOGOUT"))
             (Maildir folders root)))
(%spec-rm root)
r
```
---
    (("a OK [CAPABILITY IMAP4rev1 IMAP4rev2 LITERAL+ SASL-IR ENABLE IDLE UIDPLUS MOVE UNSELECT NAMESPACE CHILDREN ESEARCH SEARCHRES LIST-EXTENDED LIST-STATUS SPECIAL-USE BINARY STATUS=SIZE] Logged in" "* ENABLED IMAP4rev2" "b OK ENABLE completed" "c OK CREATE completed" "* LIST (\\HasNoChildren) \"/\" {5}" "Café" "d OK LIST completed" "* BYE Logging out" "e OK LOGOUT completed") ("a OK [CAPABILITY IMAP4rev1 IMAP4rev2 LITERAL+ SASL-IR ENABLE IDLE UIDPLUS MOVE UNSELECT NAMESPACE CHILDREN ESEARCH SEARCHRES LIST-EXTENDED LIST-STATUS SPECIAL-USE BINARY STATUS=SIZE] Logged in" "* LIST (\\HasNoChildren) \"/\" \"Caf&AOk-\"" "b OK LIST completed" "* FLAGS (\\Answered \\Flagged \\Deleted \\Seen \\Draft $Forwarded)" "* 0 EXISTS" "* 0 RECENT" "* OK [UIDVALIDITY V] UIDs valid" "* OK [UIDNEXT 1] Predicted next UID" "* OK [PERMANENTFLAGS (\\Answered \\Flagged \\Deleted \\Seen \\Draft $Forwarded)] Flags kept" "c OK [READ-WRITE] SELECT completed" "* BYE Logging out" "d OK LOGOUT completed") (("INBOX") ("Archive") ("Café") ("Lists" "x-lang") ("Sent")))

## NULs

### BINARY of a part holding NULs: a literal8, its bytes as they are

```x
(def root (%is-store))
(def w (Wire script "a LOGIN ann pw\r\nb SELECT INBOX\r\nc FETCH 2 (BINARY.PEEK[2] BINARY.SIZE[2])\r\nd LOGOUT\r\n"))
(Imap serve w (%is-opts root))
(%spec-rm root)
(def out (Wire output-bytes w))
(def at (Bytes find out "* 2 FETCH"))
(def end (Bytes find (Bytes sub out at (int- (Bytes length out) at)) "c OK"))
(Bytes hex (Bytes sub out at end))
```
---
    "2a2032204645544348202842494e4152595b325d207e7b337d0d0a0001022042494e4152592e53495a455b325d2033290d0a"

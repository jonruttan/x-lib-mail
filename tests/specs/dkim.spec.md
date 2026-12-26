# Dkim: DKIM signatures, relaxed/relaxed
# @weight 2

DKIM (RFC 6376): a signature over a message's body and named fields, by a key
whose public half the signing domain publishes as a TXT record.

The RFC 8463 cases use Appendix A's example: the Ed25519 key is RFC 8032 7.1
test 1's seed, the record and the bh= value are A.2's and A.3's, and the
message is A.3's with its first DKIM-Signature written on one line (relaxed
canonicalisation reads a fold as the space it stands for).

## body-hash

### RFC 8463 A.3's body hashes to its bh= value

```x
(import mail/dkim)
(Dkim body-hash "From: Joe SixPack <joe@football.example.com>\r\n\r\nHi.\r\n\r\nWe lost the game.  Are you hungry yet?\r\n\r\nJoe.\r\n")
```
---
    "2jUSOH9NhtVGCQWNr9BrIAPreKQjO6Sn7XIkfJVOzv8="

### an empty body hashes as no bytes: SHA-256 of the empty string

```x
(import mail/dkim)
(Dkim body-hash "A: 1\r\n\r\n")
```
---
    "47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU="

### runs of space, trailing space, LF line ends and trailing empty lines do not change it

```x
(import mail/dkim)
(Str8 =? (Dkim body-hash "A: 1\r\n\r\nHi \t there  \r\n  two\n\r\n\r\n")
         (Dkim body-hash "A: 1\r\n\r\nHi there\r\n two\r\n"))
```
---
    #t

### a body with no line end at its end hashes as if it had one

```x
(import mail/dkim)
(Str8 =? (Dkim body-hash "A: 1\r\n\r\nHi.") (Dkim body-hash "A: 1\r\n\r\nHi.\r\n"))
```
---
    #t

## record

### an Ed25519 key's record is RFC 8463 A.2's for RFC 8032's test 1 seed

```x
(import mail/dkim)
(import x/codec/bytes)
(Dkim record (list 'ed25519 (first (Bytes of-hex "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60"))))
```
---
    "v=DKIM1; k=ed25519; p=11qYAYKxCrfVS/7TyWQHOg7hcvPapiMlrwIaaPcHURo="

### an RSA key's record holds its public key as a SubjectPublicKeyInfo; the key is one openssl makes

```x
(import mail/dkim)
(import x/codec/base64)
(import x/codec/der)
(import x/codec/bytes)
(import x/sys/proc)
(import x/sys/posix)
(import x/sys/file)
(import x/net/x509)
(def pem (Str8 append "/tmp/x-lib-mail-dkim-" (%number->str (Sys getpid)) ".pem"))
(Proc run! (list "/bin/sh" "-c" (Str8 append "openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out " pem " 2>/dev/null")))
(def key (X509 private-key (File read-all pem)))
(File unlink pem)
(def r (Dkim record key))
(def spki (Base64 decode-region (Str8 sub 18 (- (Str8 length r) 18) r)))
(def alg (first (Der items (first (rest (Der read spki))))))
(list (Str8 sub 0 18 r) (Der oid (first (rest (first (Der items (first (rest alg))))))))
```
---
    ("v=DKIM1; k=rsa; p=" "1.2.840.113549.1.1.1")

## verify

### RFC 8463 A.3's Ed25519 signature checks under A.2's record

```x
(import mail/dkim)
(Dkim verify "DKIM-Signature: v=1; a=ed25519-sha256; c=relaxed/relaxed; d=football.example.com; i=@football.example.com; q=dns/txt; s=brisbane; t=1528637909; h=from : to : subject : date : message-id : from : subject : date; bh=2jUSOH9NhtVGCQWNr9BrIAPreKQjO6Sn7XIkfJVOzv8=; b=/gCrinpcQOoIfuHNQIbq4pgh9kyIK3AQUdt9OdqQehSwhEIug4D11Bus Fa3bT3FY5OsU7ZbnKELq+eXdp1Q1Dw==\r\nFrom: Joe SixPack <joe@football.example.com>\r\nTo: Suzie Q <suzie@shopping.example.net>\r\nSubject: Is dinner ready?\r\nDate: Fri, 11 Jul 2003 21:00:37 -0700 (PDT)\r\nMessage-ID: <20030712040037.46341.5F8J@football.example.com>\r\n\r\nHi.\r\n\r\nWe lost the game.  Are you hungry yet?\r\n\r\nJoe.\r\n"
             "v=DKIM1; k=ed25519; p=11qYAYKxCrfVS/7TyWQHOg7hcvPapiMlrwIaaPcHURo=")
```
---
    #t

### the same message with its subject changed does not

```x
(import mail/dkim)
(Dkim verify "DKIM-Signature: v=1; a=ed25519-sha256; c=relaxed/relaxed; d=football.example.com; i=@football.example.com; q=dns/txt; s=brisbane; t=1528637909; h=from : to : subject : date : message-id : from : subject : date; bh=2jUSOH9NhtVGCQWNr9BrIAPreKQjO6Sn7XIkfJVOzv8=; b=/gCrinpcQOoIfuHNQIbq4pgh9kyIK3AQUdt9OdqQehSwhEIug4D11Bus Fa3bT3FY5OsU7ZbnKELq+eXdp1Q1Dw==\r\nFrom: Joe SixPack <joe@football.example.com>\r\nTo: Suzie Q <suzie@shopping.example.net>\r\nSubject: Is dinner ready yet?\r\nDate: Fri, 11 Jul 2003 21:00:37 -0700 (PDT)\r\nMessage-ID: <20030712040037.46341.5F8J@football.example.com>\r\n\r\nHi.\r\n\r\nWe lost the game.  Are you hungry yet?\r\n\r\nJoe.\r\n"
             "v=DKIM1; k=ed25519; p=11qYAYKxCrfVS/7TyWQHOg7hcvPapiMlrwIaaPcHURo=")
```
---
    #f

### a message with no signature field does not

```x
(import mail/dkim)
(Dkim verify "From: a@b.org\r\n\r\nhi\r\n" "v=DKIM1; k=ed25519; p=11qYAYKxCrfVS/7TyWQHOg7hcvPapiMlrwIaaPcHURo=")
```
---
    #f

### a revoked key, an empty p=, checks nothing

```x
(import mail/dkim)
(Dkim verify "DKIM-Signature: v=1; a=ed25519-sha256; c=relaxed/relaxed; d=football.example.com; i=@football.example.com; q=dns/txt; s=brisbane; t=1528637909; h=from : to : subject : date : message-id : from : subject : date; bh=2jUSOH9NhtVGCQWNr9BrIAPreKQjO6Sn7XIkfJVOzv8=; b=/gCrinpcQOoIfuHNQIbq4pgh9kyIK3AQUdt9OdqQehSwhEIug4D11Bus Fa3bT3FY5OsU7ZbnKELq+eXdp1Q1Dw==\r\nFrom: Joe SixPack <joe@football.example.com>\r\nTo: Suzie Q <suzie@shopping.example.net>\r\nSubject: Is dinner ready?\r\nDate: Fri, 11 Jul 2003 21:00:37 -0700 (PDT)\r\nMessage-ID: <20030712040037.46341.5F8J@football.example.com>\r\n\r\nHi.\r\n\r\nWe lost the game.  Are you hungry yet?\r\n\r\nJoe.\r\n"
             "v=DKIM1; k=ed25519; p=")
```
---
    #f

### simple canonicalisation is not read

```x
(import mail/dkim)
(guard (e (list (Err label e) (Err text e)))
  (Dkim verify "DKIM-Signature: v=1; a=rsa-sha256; c=simple/simple; d=a.org; s=s; h=from; bh=x; b=y\r\nFrom: a@a.org\r\n\r\n" "v=DKIM1; p=AAAA"))
```
---
    ('value "Dkim: a canonicalisation other than relaxed/relaxed")


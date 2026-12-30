# SHA-256, HMAC, base64 and random keys in plain Tcl.

namespace eval ::email_validation {
    variable sha_round {
        0x428a2f98 0x71374491 0xb5c0fbcf 0xe9b5dba5 0x3956c25b 0x59f111f1 0x923f82a4 0xab1c5ed5
        0xd807aa98 0x12835b01 0x243185be 0x550c7dc3 0x72be5d74 0x80deb1fe 0x9bdc06a7 0xc19bf174
        0xe49b69c1 0xefbe4786 0x0fc19dc6 0x240ca1cc 0x2de92c6f 0x4a7484aa 0x5cb0a9dc 0x76f988da
        0x983e5152 0xa831c66d 0xb00327c8 0xbf597fc7 0xc6e00bf3 0xd5a79147 0x06ca6351 0x14292967
        0x27b70a85 0x2e1b2138 0x4d2c6dfc 0x53380d13 0x650a7354 0x766a0abb 0x81c2c92e 0x92722c85
        0xa2bfe8a1 0xa81a664b 0xc24b8b70 0xc76c51a3 0xd192e819 0xd6990624 0xf40e3585 0x106aa070
        0x19a4c116 0x1e376c08 0x2748774c 0x34b0bcb5 0x391c0cb3 0x4ed8aa4a 0x5b9cca4f 0x682e6ff3
        0x748f82ee 0x78a5636f 0x84c87814 0x8cc70208 0x90befffa 0xa4506ceb 0xbef9a3f7 0xc67178f2
    }
    variable base64 ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/
}

# The 32 bytes of the SHA-256 of bytes.
proc ::email_validation::Sha256 {bytes} {
    variable sha_round
    set length [string length $bytes]
    append bytes \x80 [string repeat \x00 [expr {(119 - $length % 64) % 64}]] [binary format W [expr {$length * 8}]]
    set state {0x6a09e667 0xbb67ae85 0x3c6ef372 0xa54ff53a 0x510e527f 0x9b05688c 0x1f83d9ab 0x5be0cd19}
    set size [string length $bytes]
    for {set at 0} {$at < $size} {incr at 64} {
        binary scan $bytes @${at}Iu16 w
        for {set i 16} {$i < 64} {incr i} {
            set x [lindex $w [expr {$i - 15}]]
            set y [lindex $w [expr {$i - 2}]]
            lappend w [expr {([lindex $w [expr {$i - 16}]] + [lindex $w [expr {$i - 7}]]
                + ((($x >> 7) | ($x << 25)) ^ (($x >> 18) | ($x << 14)) ^ ($x >> 3)) % 0x100000000
                + ((($y >> 17) | ($y << 15)) ^ (($y >> 19) | ($y << 13)) ^ ($y >> 10)) % 0x100000000) & 0xffffffff}]
        }
        lassign $state a b c d e f g h
        foreach k $sha_round v $w {
            set t [expr {($h + $k + $v + (($e & $f) ^ (~$e & $g))
                + (((($e >> 6) | ($e << 26)) ^ (($e >> 11) | ($e << 21)) ^ (($e >> 25) | ($e << 7))) & 0xffffffff))
                & 0xffffffff}]
            set u [expr {((($a >> 2) | ($a << 30)) ^ (($a >> 13) | ($a << 19))
                ^ (($a >> 22) | ($a << 10))) & 0xffffffff}]
            set j [expr {($a & $b) ^ ($a & $c) ^ ($b & $c)}]
            set h $g
            set g $f
            set f $e
            set e [expr {($d + $t) & 0xffffffff}]
            set d $c
            set c $b
            set b $a
            set a [expr {($t + $u + $j) & 0xffffffff}]
        }
        set next {}
        foreach old $state new [list $a $b $c $d $e $f $g $h] { lappend next [expr {($old + $new) & 0xffffffff}] }
        set state $next
    }
    return [binary format I8 $state]
}

# The 32 bytes of the HMAC-SHA256 of bytes.
proc ::email_validation::Hmac {key bytes} {
    if {[string length $key] > 64} { set key [Sha256 $key] }
    binary scan [binary format a64 $key] cu64 numbers
    set inner {}
    set outer {}
    foreach number $numbers {
        lappend inner [expr {$number ^ 0x36}]
        lappend outer [expr {$number ^ 0x5c}]
    }
    return [Sha256 [binary format c64 $outer][Sha256 [binary format c64 $inner]$bytes]]
}

proc ::email_validation::EncodeBase64 {bytes} {
    variable base64
    binary scan $bytes cu* numbers
    set out {}
    foreach {a b c} $numbers {
        append out [string index $base64 [expr {$a >> 2}]]
        if {$b eq ""} { return $out[string index $base64 [expr {($a & 3) << 4}]]== }
        append out [string index $base64 [expr {($a & 3) << 4 | $b >> 4}]]
        if {$c eq ""} { return $out[string index $base64 [expr {($b & 15) << 2}]]= }
        append out [string index $base64 [expr {($b & 15) << 2 | $c >> 6}]] [string index $base64 [expr {$c & 63}]]
    }
    return $out
}

# Strict base64 with its padding; an empty text for anything else.
proc ::email_validation::DecodeBase64 {text} {
    variable base64
    if {![regexp {\A(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?\Z} $text]} { return {} }
    set numbers {}
    foreach {a b c d} [split $text {}] {
        set a [string first $a $base64]
        set b [string first $b $base64]
        lappend numbers [expr {$a << 2 | $b >> 4}]
        if {$c eq "="} break
        set c [string first $c $base64]
        lappend numbers [expr {($b & 15) << 4 | $c >> 2}]
        if {$d eq "="} break
        lappend numbers [expr {($c & 3) << 6 | [string first $d $base64]}]
    }
    return [binary format c* $numbers]
}

# Every byte is looked at, so the time says nothing about where two values differ.
proc ::email_validation::IsSame {a b} {
    if {[string length $a] != [string length $b]} { return 0 }
    binary scan $a cu* first
    binary scan $b cu* second
    set difference 0
    foreach x $first y $second { set difference [expr {$difference | ($x ^ $y)}] }
    return [expr {$difference == 0}]
}

# 32 lower-case hex digits from the system's own random numbers.
proc ::email_validation::RandomKey {} {
    if {[catch {
        set channel [open /dev/urandom r]
        fconfigure $channel -translation binary -buffersize 16
        set bytes [read $channel 16]
        close $channel
    }] || [string length $bytes] != 16} {
        Refuse argument_error "The system gives no random numbers (/dev/urandom)."
    }
    binary scan $bytes H* key
    return $key
}

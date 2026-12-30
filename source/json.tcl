# JSON. A value is read as a pair, so that a text, a number and null stay apart:
#   s <text>   n <literal>   b true|false   z {}   o <dict of names and pairs>   a <list of pairs>
# Plain makes the dicts and lists of it that a caller gets.

namespace eval ::email_validation {
    variable longest_depth 64
    # the bytes of well-formed UTF-8
    variable utf8 {^(?:[\u0001-\u007f\u0000]|[\u00c2-\u00df][\u0080-\u00bf]|\u00e0[\u00a0-\u00bf][\u0080-\u00bf]}
    append utf8 {|[\u00e1-\u00ec\u00ee\u00ef][\u0080-\u00bf]{2}|\u00ed[\u0080-\u009f][\u0080-\u00bf]}
    append utf8 {|\u00f0[\u0090-\u00bf][\u0080-\u00bf]{2}|[\u00f1-\u00f3][\u0080-\u00bf]{3}}
    append utf8 {|\u00f4[\u0080-\u008f][\u0080-\u00bf]{2})*$}
}

proc ::email_validation::NotJson {} {
    return -code error -errorcode EMAIL_VALIDATION_NOT_JSON "not JSON"
}

# The pair of a JSON text given as bytes, or an empty text when it is not JSON in UTF-8.
proc ::email_validation::ParseJson {bytes} {
    variable utf8
    if {![regexp {^[\u0001-\u007f]*$} $bytes]} {
        if {![regexp $utf8 $bytes]} { return {} }
        set bytes [encoding convertfrom utf-8 [EscapeHigh $bytes]]
    }
    set at 0
    if {[catch {ReadJson $bytes at 0} value options]} {
        if {[dict get $options -errorcode] eq "EMAIL_VALIDATION_NOT_JSON"} { return {} }
        return -options $options $value
    }
    SkipBlanks $bytes at
    return [expr {$at == [string length $bytes] ? $value : {}}]
}

# The object of a JSON text, or an empty text for anything else.
proc ::email_validation::ParseObject {bytes} {
    set value [ParseJson $bytes]
    return [expr {[lindex $value 0] eq "o" ? $value : {}}]
}

# Characters above U+FFFF as JSON escapes: Tcl 8.5 and some builds of 8.6 read their four bytes as four characters.
proc ::email_validation::EscapeHigh {bytes} {
    set out {}
    set at 0
    while {[regexp -indices -start $at {[\u00f0-\u00f4][\u0080-\u00bf]{3}} $bytes where]} {
        lassign $where first last
        binary scan [string range $bytes $first $last] cu4 four
        lassign $four a b c d
        set code [expr {(($a & 7) << 18 | ($b & 63) << 12 | ($c & 63) << 6 | ($d & 63)) - 0x10000}]
        append out [string range $bytes $at [expr {$first - 1}]] \
            [format {\u%04x\u%04x} [expr {0xd800 | $code >> 10}] [expr {0xdc00 | $code & 0x3ff}]]
        set at [expr {$last + 1}]
    }
    return [append out [string range $bytes $at end]]
}

proc ::email_validation::SkipBlanks {text at_name} {
    upvar 1 $at_name at
    regexp -indices -start $at {\A[ \t\n\r]*} $text where
    set at [expr {[lindex $where 1] + 1}]
}

proc ::email_validation::ReadJson {text at_name depth} {
    variable longest_depth
    upvar 1 $at_name at
    if {$depth >= $longest_depth} NotJson
    SkipBlanks $text at
    switch -- [string index $text $at] {
        "\"" { return [list s [ReadString $text at]] }
        "\{" {
            set object [dict create]
            incr at
            SkipBlanks $text at
            if {[string index $text $at] eq "\}"} {
                incr at
                return [list o $object]
            }
            while 1 {
                SkipBlanks $text at
                if {[string index $text $at] ne "\""} NotJson
                set name [ReadString $text at]
                SkipBlanks $text at
                if {[string index $text $at] ne ":"} NotJson
                incr at
                dict set object $name [ReadJson $text at [expr {$depth + 1}]]
                SkipBlanks $text at
                set next [string index $text $at]
                incr at
                if {$next eq "\}"} { return [list o $object] }
                if {$next ne ","} NotJson
            }
        }
        "\[" {
            set list {}
            incr at
            SkipBlanks $text at
            if {[string index $text $at] eq "\]"} {
                incr at
                return [list a $list]
            }
            while 1 {
                lappend list [ReadJson $text at [expr {$depth + 1}]]
                SkipBlanks $text at
                set next [string index $text $at]
                incr at
                if {$next eq "\]"} { return [list a $list] }
                if {$next ne ","} NotJson
            }
        }
    }
    if {[regexp -start $at {\A(?:true|false|null)} $text word]} {
        incr at [string length $word]
        return [expr {$word eq "null" ? {z {}} : [list b $word]}]
    }
    if {![regexp -start $at {\A-?(?:0|[1-9][0-9]*)(?:[.][0-9]+)?(?:[eE][+-]?[0-9]+)?} $text number]} NotJson
    incr at [string length $number]
    if {![InRange $number]} NotJson
    return [list n $number]
}

# Whether Tcl can count with a number: whole ones of 64 bits, others as a double.
proc ::email_validation::InRange {number} {
    if {[regexp {^-?[0-9]+$} $number]} {
        if {[string length $number] > 20} { return 0 }
        return [expr {$number >= -9223372036854775808 && $number <= 9223372036854775807}]
    }
    return [expr {[scan $number %f value] == 1 && abs($value) <= 1.7976931348623157e308}]
}

proc ::email_validation::ReadString {text at_name} {
    upvar 1 $at_name at
    set token {\A"(?:[^"\\\u0000-\u001f]|\\(?:["\\/bfnrt]|u[0-9a-fA-F]{4}))*"}
    if {![regexp -indices -start $at $token $text where]} NotJson
    set raw [string range $text [expr {$at + 1}] [expr {[lindex $where 1] - 1}]]
    set at [expr {[lindex $where 1] + 1}]
    if {[string first \\ $raw] < 0} { return $raw }
    set out {}
    set from 0
    while {[set slash [string first \\ $raw $from]] >= 0} {
        append out [string range $raw $from [expr {$slash - 1}]]
        set letter [string index $raw [expr {$slash + 1}]]
        set from [expr {$slash + 2}]
        if {$letter ne "u"} {
            append out [string map [list b \b f \f n \n r \r t \t] $letter]
            continue
        }
        scan [string range $raw $from [expr {$from + 3}]] %x code
        incr from 4
        if {$code >= 0xd800 && $code <= 0xdbff
                && [regexp -start $from {\A\\u([dD][c-fC-F][0-9a-fA-F]{2})} $raw all low]} {
            scan $low %x low
            incr from 6
            append out [Character [expr {0x10000 + (($code & 0x3ff) << 10 | $low & 0x3ff)}]]
        } elseif {$code >= 0xd800 && $code <= 0xdfff} {
            append out \ufffd
        } else {
            append out [format %c $code]
        }
    }
    return [append out [string range $raw $from end]]
}

# A character above U+FFFF: one character where Tcl has them, else the two surrogates.
proc ::email_validation::Character {code} {
    set one [format %c $code]
    if {[scan $one %c] == $code} { return $one }
    set code [expr {$code - 0x10000}]
    return [format %c%c [expr {0xd800 | $code >> 10}] [expr {0xdc00 | $code & 0x3ff}]]
}

proc ::email_validation::Plain {value} {
    lassign $value type content
    switch -- $type {
        o {
            set out [dict create]
            dict for {name item} $content { dict set out $name [Plain $item] }
            return $out
        }
        a {
            set out {}
            foreach item $content { lappend out [Plain $item] }
            return $out
        }
    }
    return $content
}

# The pair under a name of an object; an empty text when there is none.
proc ::email_validation::Field {value name} {
    if {[lindex $value 0] ne "o" || ![dict exists [lindex $value 1] $name]} { return {} }
    return [dict get [lindex $value 1] $name]
}

# The same for a text; a number is none.
proc ::email_validation::TextField {value name} {
    set field [Field $value $name]
    if {[lindex $field 0] eq "s"} { return [lindex $field 1] }
    return {}
}

# A JSON string in ASCII.
proc ::email_validation::JsonString {text what} {
    # what Tcl 8.5 and some builds of 8.6 make of a character above U+FFFF, when they read it from a file
    if {[string length [encoding convertfrom utf-8 \xf0\x9f\x98\x80]] == 4} {
        Demand [expr {![regexp {[\u00f0-\u00f4][\u0080-\u00bf]{3}} $text]}] \
            "$what holds a character that this Tcl cannot read (above U+FFFF)."
    }
    if {[regexp {^[ !#-\[\]-~]*$} $text]} { return "\"$text\"" }
    set out {}
    set high 0
    foreach character [split $text {}] {
        scan $character %c code
        set is_low [expr {$code >= 0xdc00 && $code <= 0xdfff}]
        Demand [expr {$high == $is_low}] "$what holds half of a character."
        set high [expr {$code >= 0xd800 && $code <= 0xdbff}]
        if {$character eq "\"" || $character eq "\\"} {
            append out \\ $character
        } elseif {$code >= 32 && $code < 127} {
            append out $character
        } elseif {$code > 0xffff} {
            incr code -0x10000
            append out [format {\u%04x\u%04x} [expr {0xd800 | $code >> 10}] [expr {0xdc00 | $code & 0x3ff}]]
        } else {
            append out [format {\u%04x} $code]
        }
    }
    Demand [expr {!$high}] "$what holds half of a character."
    return "\"$out\""
}

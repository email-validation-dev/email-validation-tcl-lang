# The HTTP client: the system's curl program.
#
# A transport is a command that is called with one more argument, the request, a dict:
#   method url headers   headers is a flat list of names and values
#   body                 the bytes to send, or
#   file                 the full path of the file to send
#   timeout              seconds, for the connection and
#   transfer             0: for the whole call, 1: the longest time without a byte moving
#   drain                seconds more, that a body of this size may take
#   receive              see below
# It returns a dict with status, headers and body. To give a large answer piece by piece it can call the command in
# "receive" with the status, the headers and a piece (first an empty one, before the body), and stop when that returns
# 0. It never follows a redirect. When there is no answer it raises an error, with the error code
# {EMAIL_VALIDATION timeout} when the time was up.

namespace eval ::email_validation {
    # Seconds that a transfer may take as a whole.
    variable longest_transfer 3600
    # Bytes of a body that go to curl over the pipe; a longer one goes through a private file, because older versions of
    # curl limit a line of their configuration. So does one with a zero byte, which would end the line.
    variable longest_line 32000
    # Bytes at the end of an answer that wait until it is known what they are.
    variable longest_end 8192
}

# The transport of a client that has none of its own. -cafile is a PEM file with the certificates to trust in place of
# the system's, -curl the program.
proc ::email_validation::curl_transport {args} { Public ::email_validation::CurlTransport $args }

proc ::email_validation::CurlTransport {given} {
    set options [Options $given {cafile curl}]
    set cafile {}
    if {[dict exists $options cafile]} {
        set cafile [SafePath [dict get $options cafile] "The option -cafile must name a file."]
    }
    set program [Get $options curl curl]
    Demand [expr {$program ne ""}] "The option -curl must name a program."
    if {$program ne "curl"} { set program [SafePath $program "The option -curl must name a program."] }
    return [list ::email_validation::Curl $cafile $program]
}

proc ::email_validation::Curl {cafile program request} {
    variable longest_line
    set request [dict merge {method GET headers {} body {} timeout 30 transfer 0 drain 0 receive {}} $request]
    set temporary {}
    set code [catch {
        if {[dict exists $request file]} {
            set file [dict get $request file]
        } elseif {[string length [dict get $request body]] > $longest_line
                || [string first \x00 [dict get $request body]] >= 0} {
            set file [set temporary [TemporaryFile [dict get $request body]]]
            dict set request body {}
        } else {
            set file {}
        }
        RunCurl $program [CurlConfig $cafile $file $request] $request
    } result options]
    if {$temporary ne ""} { catch { file delete -- $temporary } }
    return -options $options $result
}

# A value in curl's configuration.
proc ::email_validation::Quoted {text} {
    return "\"[string map [list \\ \\\\ \" \\\" \n \\n \r \\r \t \\t \v \\v] $text]\""
}

# Everything that is not the same for each call goes to curl over the pipe: arguments show in the list of processes.
proc ::email_validation::CurlConfig {cafile file request} {
    variable longest_transfer
    dict with request {}
    set lines [list "url = [Quoted $url]" "request = [Quoted $method]"]
    # curl's own Expect header would make it wait before a body
    lappend lines {header = "Expect:"}
    foreach {name value} $headers {
        if {[regexp {[\u0000-\u001f\u007f]} $name$value]} { error "a header with a control character" }
        lappend lines "header = [Quoted "$name: $value"]"
    }
    if {$file ne ""} {
        lappend lines "upload-file = [Quoted [encoding convertto $file]]"
    } elseif {$body ne ""} {
        lappend lines "data-raw = [Quoted $body]"
    } elseif {$method eq "POST"} {
        lappend lines {header = "Content-Length: 0"}
    }
    if {$cafile ne ""} { lappend lines "cacert = [Quoted [encoding convertto $cafile]]" }
    # for curl 0.000 is no limit
    set timeout [expr {max($timeout, 0.001)}]
    lappend lines "connect-timeout = [format %.3f $timeout]"
    if {$transfer} {
        lappend lines "speed-limit = 1" "speed-time = [expr {int(ceil(min($timeout + $drain, 1e9)))}]" \
            "max-time = [format %.3f [expr {max($timeout, $longest_transfer)}]]"
    } else {
        lappend lines "max-time = [format %.3f [expr {$timeout + $drain}]]"
    }
    return [join $lines \n]
}

proc ::email_validation::Unreachable {why} {
    return -code error -errorcode [list EMAIL_VALIDATION $why] "no answer"
}

proc ::email_validation::RunCurl {program config request} {
    variable longest_end
    set found [auto_execok $program]
    if {$found eq "" || ![file executable [lindex $found 0]]} { Unreachable no_curl }
    set proto [expr {[string match http://* [dict get $request url]] ? "=http" : "=https"}]
    # Tcl 8.5 cannot close one half of a pipe, and "<<" would write the key into a file: sed ends at the empty line, and
    # with it curl's input
    set command [list env LC_ALL=C sed {/^$/q} | [lindex $found 0] -q --config - --silent --include --no-buffer \
        --globoff --http1.1 --proto $proto --tlsv1.2 --max-redirs 0 --noproxy * \
        --write-out {\n%{size_download}} 2>/dev/null]
    if {[catch { open |$command r+ } pipe]} { Unreachable no_curl }
    set stopped 0
    set failed [catch {
        fconfigure $pipe -translation binary -buffersize 65536
        catch {
            puts $pipe "$config\n"
            flush $pipe
        }
        set head [ReadHead $pipe]
        if {$head ne ""} {
            lassign $head status headers
            set receive [list {*}[dict get $request receive] $status $headers]
            set body {}
            if {[dict get $request receive] eq ""} { set receive {::email_validation::Gather body} }
            set size 0
            set held {}
            set more [{*}$receive {}]
            while {$more && [set piece [read $pipe 65536]] ne ""} {
                append held $piece
                set free [expr {[string length $held] - $longest_end}]
                if {$free > 0} {
                    set more [{*}$receive [string range $held 0 [expr {$free - 1}]]]
                    incr size $free
                    set held [string range $held $free end]
                }
            }
            set stopped [expr {!$more}]
            if {$more} {
                # After the body come trailers, as a server may send them, and then the size of the body by itself.
                if {![regexp {\n([0-9]{1,15})(?:\.0+)?$} $held all total]} { Unreachable unreachable }
                scan $total %ld total
                set rest [expr {$total - $size}]
                if {$rest < 0 || $rest > [string length $held] - [string length $all]} { Unreachable unreachable }
                if {$rest > 0} { {*}$receive [string range $held 0 [expr {$rest - 1}]] }
                set size $total
            }
        }
    } result options]
    if {$failed || $stopped} {
        # nobody waits for the rest: without blocking, close does not either
        catch { fconfigure $pipe -blocking 0 }
        catch { close $pipe }
        if {$failed} { return -options $options $result }
        return [dict create status $status headers $headers body {}]
    }
    set code 0
    if {[catch { close $pipe } result options]} {
        set errorcode [dict get $options -errorcode]
        set code [expr {[lindex $errorcode 0] eq "CHILDSTATUS" ? [lindex $errorcode 2] : -1}]
    }
    if {$head eq ""} {
        switch -- $code {
            2 - 126 - 127 { Unreachable no_curl }
            28 { Unreachable timeout }
        }
        Unreachable unreachable
    }
    set length [HeaderOf $headers Content-Length]
    if {![regexp {^[0-9]*$} $length]} { Unreachable unreachable }
    # an error can come before curl has sent the whole body: it counts when all of it arrived
    if {$code in {55 56} && $status >= 400 && $length eq $size} { set code 0 }
    if {$code == 28} { Unreachable timeout }
    if {$code != 0} { Unreachable unreachable }
    # without a length nothing says that a file is complete
    if {[dict get $request transfer] && [dict get $request method] eq "GET" && $status < 300 && $length eq ""
            && ![string match -nocase *chunked* [HeaderOf $headers Transfer-Encoding]]} {
        Unreachable unreachable
    }
    return [dict create status $status headers $headers body $body]
}

# Takes the pieces of an answer for a request without a receiver.
proc ::email_validation::Gather {name piece} {
    upvar 1 $name body
    append body $piece
    return 1
}

# The status and the headers of the final answer; empty when none came. Byte by byte, because a read of a larger piece
# waits until it is full.
proc ::email_validation::ReadHead {pipe} {
    while 1 {
        set lines {}
        set line {}
        set size 0
        while 1 {
            set byte [read $pipe 1]
            if {$byte eq "" || [incr size] > 200000} { return {} }
            if {$byte ne "\n"} {
                append line $byte
                continue
            }
            set line [string trimright $line \r]
            if {$line eq ""} break
            lappend lines $line
            set line {}
        }
        if {![regexp {^HTTP/[0-9.]+ ([1-9][0-9][0-9])(?: |$)} [lindex $lines 0] all status]} { return {} }
        # 100 and 103 come before the answer
        if {$status < 200} continue
        set headers {}
        foreach line [lrange $lines 1 end] {
            if {[regexp {^([^:\s]+):[ \t]*(.*?)[ \t]*$} $line all name value]} { lappend headers $name $value }
        }
        return [list $status $headers]
    }
}

# The first value of a header, its name in any case; empty when there is none.
proc ::email_validation::HeaderOf {headers wanted} {
    foreach {name value} $headers {
        if {[string equal -nocase $name $wanted]} { return $value }
    }
    return {}
}

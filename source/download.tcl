# Results into a file. The bytes go into a part file beside it, which is moved onto the path when it is complete.

namespace eval ::email_validation {
    # of each download under way: its number and the name of a value
    variable downloads
    array set downloads {}
}

# Gives the size of the file in bytes.
proc ::email_validation::Download {id job_id path given} {
    variable counter
    variable downloads
    set path [SafePath $path "The path must name a file."]
    set options [Options $given {filter columns escape_formulas resume request_timeout} {range}]
    Demand [expr {![dict exists $options range]}] "A download has no range: it goes on by itself."
    set options [Shape $options]
    set resume [Truth [Get $options resume true] resume]
    set filter [Get $options filter all]
    set raw [expr {[Get $options escape_formulas true] eq "false"}]
    set columns [Get $options columns original]
    # the files that the API serves in parts
    set in_parts [expr {$columns eq "original" && ($filter eq "all" || ($raw && $filter in {valid invalid unknown}))}]

    set target [SettledPath $path]
    set part $target.$job_id.[string map {, +} $filter]-$columns-[expr {$raw ? "raw" : "escaped"}].part
    set number [incr counter]
    foreach {name value} [list target $target part $part channel {} before 0 size 0 total {} status 0 made 0 \
            content_range {}] {
        set downloads($number,$name) $value
    }
    set code [catch {
        FetchFile $id $job_id $number $options [expr {$in_parts && $resume}]
        set downloads($number,size)
    } result failure]
    if {$downloads($number,channel) ne ""} { catch { close $downloads($number,channel) } }
    # a part that cannot go on is of no use
    if {$code && !$in_parts && $downloads($number,made)} { catch { file delete -- $part } }
    array unset downloads $number,*
    return -options $failure $result
}

proc ::email_validation::FetchFile {id job_id number options resume} {
    variable downloads
    set part $downloads($number,part)
    set type [TypeOf $part]
    if {$type ni {{} file}} { Refuse file_error "The partial download is not a regular file." }
    if {$resume && $type eq "file"} {
        file lstat $part found
        # another name of the same file, or one of another user, is not ours to write to
        if {$found(nlink) == 1 && [file owned $part]} {
            set downloads($number,before) $found(size)
            set downloads($number,mark) [list $found(dev) $found(ino) $found(size) $found(nlink) file]
        }
    }
    set before $downloads($number,before)
    set range [expr {$before > 0 ? "bytes=$before-" : ""}]
    if {[catch {
        Send $id [ResultsCall $job_id $options $range \
            accept [list ::email_validation::AcceptResults [expr {$before > 0 ? "any" : "whole"}] \
                [list ::email_validation::BeginFile $number]] \
            take [list ::email_validation::WriteFile $number] \
            refused [list ::email_validation::KeepRange $number]]
    } result failure]} {
        if {$before == 0 || [dict get [error_info $failure] status] != 416} { return -options $failure $result }
        # 416 also comes for a part that holds the whole file already
        if {$downloads($number,content_range) ne "bytes */$before"} {
            catch { file delete -- $part }
            return -options $failure $result
        }
        CheckMark $number
        set downloads($number,size) $before
    } else {
        FinishPart $number
    }
    if {[catch {
        # the file that is replaced keeps its rights; a new one is for this user alone
        set target $downloads($number,target)
        set type [TypeOf $target]
        if {$type ni {{} file}} { Refuse file_error "The download path is not a regular file." }
        file attributes $part -permissions \
            [expr {$type eq "file" ? [file attributes $target -permissions] : "0600"}]
        file rename -force -- $part $target
    } result failure]} { FileFailed "The download could not be moved into place" $failure }
}

# The path with its links followed, so that the file behind a link is replaced and not the link.
proc ::email_validation::SettledPath {path} {
    set links 0
    while {[set type [TypeOf $path]] eq "link"} {
        if {[incr links] > 40} { Refuse file_error "The download path is a link that never ends." }
        set next [file readlink $path]
        if {[string index $next 0] ne "/"} { set next [string range $path 0 [string last / $path]]$next }
        set path $next
    }
    if {$type eq "" && $links} { Refuse file_error "The download path is a link that leads nowhere." }
    if {$type ni {{} file}} { Refuse file_error "The download path is not a regular file." }
    return $path
}

# Keeps what an answer outside 2xx says about the size of the file.
proc ::email_validation::KeepRange {number status headers} {
    variable downloads
    set downloads($number,content_range) [HeaderOf $headers Content-Range]
}

# Raises an error when the part file is not the one that was looked at.
proc ::email_validation::CheckMark {number} {
    variable downloads
    if {[catch { file lstat $downloads($number,part) now }]
            || [list $now(dev) $now(ino) $now(size) $now(nlink) $now(type)] ne $downloads($number,mark)} {
        Refuse file_error "The partial download was changed by another program."
    }
}

# Opens the part file for an answer that was accepted.
proc ::email_validation::BeginFile {number status headers} {
    variable downloads
    set part $downloads($number,part)
    set before $downloads($number,before)
    set length [HeaderOf $headers Content-Length]
    set downloads($number,status) $status
    set downloads($number,headers) $headers
    if {$status == 206} {
        if {![regexp {^bytes ([0-9]{1,15})-([0-9]{1,15})/([0-9]{1,15})$} [HeaderOf $headers Content-Range] \
                all first last total]} { Mismatch $number }
        foreach name {first last total} { scan [set $name] %ld $name }
        if {$first != $before || $last < $first || $last >= $total} { Mismatch $number }
        set downloads($number,total) $total
    } else {
        set before 0
        if {[regexp {^[0-9]{1,15}$} $length]} { scan $length %ld downloads($number,total) }
    }
    set downloads($number,size) $before
    if {[catch {
        if {$status == 206} {
            CheckMark $number
            set channel [open $part {WRONLY APPEND}]
            set downloads($number,channel) $channel
            fconfigure $channel -translation binary
            CheckMark $number
            file attributes $part -permissions 0600
        } else {
            file delete -- $part
            set downloads($number,channel) [NewFile $part]
            file lstat $part found
            set downloads($number,mark) [list $found(dev) $found(ino) $found(size) $found(nlink) file]
        }
        set downloads($number,made) 1
    } result failure]} { FileFailed "The partial download could not be opened" $failure }
}

proc ::email_validation::WriteFile {number piece} {
    variable downloads
    if {[catch { puts -nonewline $downloads($number,channel) $piece } result failure]} {
        DropPart $number $failure
    }
    incr downloads($number,size) [string length $piece]
}

# Bytes that were not written leave a hole, so the part cannot go on.
proc ::email_validation::DropPart {number failure} {
    variable downloads
    catch { close $downloads($number,channel) }
    set downloads($number,channel) {}
    catch { file delete -- $downloads($number,part) }
    FileFailed "The partial download could not be written" $failure
}

proc ::email_validation::FinishPart {number} {
    variable downloads
    set channel $downloads($number,channel)
    if {[catch { flush $channel } result failure]} { DropPart $number $failure }
    set downloads($number,channel) {}
    # a full disk can show itself here
    if {[catch { close $channel } result failure]} { DropPart $number $failure }
    set total $downloads($number,total)
    if {$total ne "" && $downloads($number,size) != $total} { Mismatch $number }
    # what is moved must be the file that was written
    lset downloads($number,mark) 2 $downloads($number,size)
    CheckMark $number
}

proc ::email_validation::Mismatch {number} {
    variable downloads
    Unexpected $downloads($number,status) $downloads($number,headers) \
        "The partial download does not match the result file."
}

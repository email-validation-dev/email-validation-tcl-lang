# Names of files. Tcl reads a name that begins with "|" as a program to run and, up to 8.6, one that begins with "~" as
# a home folder. A name that begins with "/" is always a file, so every name of the caller is made one.

namespace eval ::email_validation {}

proc ::email_validation::SafePath {path message} {
    Demand [expr {$path ne "" && [string first \x00 $path] < 0}] $message
    if {[string index $path 0] eq "/"} { return $path }
    return [string trimright [pwd] /]/$path
}

# The kind of what stands at a path (file, directory, link, fifo ...), without following a link; empty for nothing.
proc ::email_validation::TypeOf {path} {
    if {[catch {file lstat $path found}]} { return {} }
    return $found(type)
}

# Raises a file_error with the system's words, which name no path.
proc ::email_validation::FileFailed {what options} {
    set code [dict get $options -errorcode]
    if {[IsOurs $code]} { Refuse file_error [dict get [lindex $code 2] message] }
    Refuse file_error "$what[expr {[lindex $code 0] eq "POSIX" ? ": [lindex $code 2]" : {}}]."
}

# A new file for this user alone, open for bytes. EXCL also refuses a link that stands there.
proc ::email_validation::NewFile {path} {
    set channel [open $path {WRONLY CREAT EXCL} 0600]
    fconfigure $channel -translation binary
    return $channel
}

# A private temporary file with these bytes; gives its path.
proc ::email_validation::TemporaryFile {bytes} {
    set folder /tmp
    if {[info exists ::env(TMPDIR)] && [string match /* $::env(TMPDIR)] && [file isdirectory $::env(TMPDIR)]
            && [file writable $::env(TMPDIR)]} {
        set folder [string trimright $::env(TMPDIR) /]
    }
    set path $folder/email-validation-[RandomKey]
    set channel [NewFile $path]
    if {[catch {
        puts -nonewline $channel $bytes
        flush $channel
    } result options] | [catch { close $channel } closed closing]} {
        catch { file delete -- $path }
        return -code error "The temporary file could not be written."
    }
    return $path
}

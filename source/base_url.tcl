# What a base URL must look like.

namespace eval ::email_validation {}

# Anything but us and eu is refused, a blank text too: a wrong word must not send the addresses of a customer in the EU
# to the US.
proc ::email_validation::RegionUrl {region} {
    variable default_base_url
    variable eu_base_url
    switch -- [string tolower [string trim $region]] {
        us { return $default_base_url }
        eu { return $eu_base_url }
    }
    Refuse argument_error "The region must be \"us\" or \"eu\" (leave it out for the US)."
}

proc ::email_validation::CheckedUrl {url} {
    Demand [IsBaseUrl $url] "The base URL must be an https URL that names a host (plain http only to localhost)."
    return [string trimright $url /]
}

proc ::email_validation::IsBaseUrl {url} {
    # a query or a fragment would swallow the path of every call
    if {![regexp {\A[!-~]+\Z} $url] || [regexp {[?#\\]} $url]} { return 0 }
    # plain http only to this machine
    if {[regexp {\Ahttp://} $url]} {
        return [regexp {\Ahttp://(?:localhost|127[.]0[.]0[.]1|\[::1\])(?::[0-9]*)?(?:/.*)?\Z} $url]
    }
    if {![regexp {\Ahttps://([^/]*)} $url all authority]} { return 0 }
    # host and port, without a user name in front
    set place [string range $authority [expr {[string last @ $authority] + 1}] end]
    if {[string index $place 0] eq "\["} {
        if {![regexp {\A\[([^]]*)\](?::[0-9]*)?\Z} $place all host]} { return 0 }
    } elseif {![regexp {\A([^:]*)(?::[0-9]*)?\Z} $place all host]} {
        return 0
    }
    return [NamesHost $host]
}

# Whether a host, percent-decoded, holds something other than dots and colons, and nothing that no host has.
proc ::email_validation::NamesHost {host} {
    if {[regexp {%(?![0-9a-fA-F]{2})} $host]} { return 0 }
    set named 0
    foreach {all escape} [regexp -all -inline {%([0-9a-fA-F]{2})|.} $host] {
        if {$escape ne ""} { scan $escape %x code } else { scan $all %c code }
        if {$code <= 32 || $code == 127 || [string first [format %c $code] "\"<>^`{|}\\/?#@"] >= 0} { return 0 }
        if {$code != 46 && $code != 58} { set named 1 }
    }
    return $named
}

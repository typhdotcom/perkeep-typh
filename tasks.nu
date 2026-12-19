# A private Perkeep: config, identity, blobs, index and cache all live in
# .perkeep, unless PERKEEP_STATE says otherwise, through the variables
# Perkeep itself reads; the binaries built from the sibling fork checkout come
# first on PATH. It listens on PERKEEP_LISTEN.
const root = path self .
const state = path self .perkeep
$env.PERKEEP_STATE = ($env.PERKEEP_STATE? | default $state)
$env.PERKEEP_LISTEN = ($env.PERKEEP_LISTEN? | default "localhost:3179")
$env.CAMLI_CONFIG_DIR = ($env.PERKEEP_STATE | path join config)
$env.CAMLI_VAR_DIR = ($env.PERKEEP_STATE | path join var)
$env.PERKEEP_CACHE_DIR = ($env.PERKEEP_STATE | path join cache)
$env.PATH = ($env.PATH | prepend ($env.PERKEEP_STATE | path join bin))

# Resolve the sibling fork checkout: PERKEEP_SRC, ../forks/perkeep, or ../perkeep.
def fork-src []: nothing -> path {
    if ($env.PERKEEP_SRC? | is-not-empty) {
        return ($env.PERKEEP_SRC | path expand)
    }
    let candidates = [
        ($root | path join .. forks perkeep | path expand)
        ($root | path join .. perkeep | path expand)
    ]
    let found = ($candidates | where {|c| $c | path exists })
    if ($found | is-empty) {
        error make {msg: $"fork checkout not found (checked ($candidates | str join ', '); set PERKEEP_SRC)"}
    }
    $found.0
}

def main [] {
    print "usage: nu tasks.nu <task>"
    print ""
    print "tasks:"
    print "  check           evaluate the flake and run its checks"
    print "  fmt             rewrite the tree with the flake's formatters"
    print "  build           build perkeepd and the pk tools from the sibling fork into .perkeep/bin"
    print "  test [PKGS...]  run go test in the sibling fork checkout"
    print "  serve           build, then run the private perkeepd"
    print "  collect         collect a store: only what is live, in place"
}

# Evaluate the flake and run its checks
def "main check" [] {
    nix flake check
}

# Rewrite the tree with the flake's formatters
def "main fmt" [] {
    nix fmt
}

# Build perkeepd and the pk tools from the sibling fork into .perkeep/bin
def "main build" [] {
    cd (fork-src)
    with-env {
        GOBIN: ($env.PERKEEP_STATE | path join bin)
        GOEXPERIMENT: "nojsonv2"
    } {
        go install ./server/perkeepd ./cmd/pk ./cmd/pk-put ./cmd/pk-get ./cmd/pk-mount
    }
}

# Run go test in the sibling fork checkout
def --wrapped "main test" [...args: string] {
    cd (fork-src)
    with-env { GOEXPERIMENT: "nojsonv2" } {
        go test ...$args
    }
}

# Build, then run the private perkeepd. Its first run writes its config and
# identity.
def "main serve" [] {
    main build
    perkeepd -listen $env.PERKEEP_LISTEN -openbrowser=false
}

# Collect a store: everything live is copied into a fresh store beside it,
# checked, and put in its place, with the old var kept as var.<time> until
# removed. The user unit serving the store, and those bound to it, are
# stopped meanwhile.
def "main collect" [
    --state: path = "~/.local/state/perkeep" # the store's PERKEEP_STATE
    --unit: string = "perkeepd.service" # the user unit serving it, or "" for none
] {
    let state = $state | path expand
    let var = $state | path join var
    let new = $state | path join var.new
    if ($new | path exists) {
        error make {msg: $"($new) exists: a collection stopped partway; remove it to start again"}
    }
    let work = mktemp -d -t perkeep-collect.XXXXXX
    let bin = $work | path join bin
    cd (fork-src)
    with-env {GOBIN: $bin, GOEXPERIMENT: "nojsonv2"} { go install ./server/perkeepd ./cmd/pk }
    let config = open ($state | path join config server-config.json)
    $config | to json | save ($work | path join src.json)
    $config
    | merge {blobPath: ($new | path join blobs), sqlite: ($new | path join index.sqlite)}
    | to json | save ($work | path join dest.json)
    mkdir ($new | path join blobs)
    let src = "localhost:3301"
    let dest = "localhost:3302"
    # Units bound to it stop with it; those running start again after.
    let bound = if $unit == "" { [] } else {
        systemctl --user show -p BoundBy -p RequiredBy --value $unit
        | split row -r '\s+' | where $it != ""
        | where {|u| (systemctl --user is-active $u | complete).stdout | str trim | $in == "active" }
    }
    if $unit != "" { systemctl --user stop $unit }
    let ok = try {
        serve $bin ($work | path join src.json) $src $work
        serve $bin ($work | path join dest.json) $dest $work
        let copied = ^($bin | path join pk) gc -src $"http://($src)" -dest $"http://($dest)" -report ($work | path join report.jsonl)
        print $copied
        let after = ^($bin | path join pk) gc -src $"http://($dest)"
        let live = {|out|
            $out | lines | parse -r '^(?<k>live|unreachable)\s+(?<blobs>\d+) blobs\s+(?<bytes>\d+)'
            | reduce -f {} {|r, acc| $acc | insert $r.k {blobs: $r.blobs, bytes: $r.bytes} }
        }
        let was = do $live $copied
        let now = do $live $after
        if $now.live != $was.live or $now.unreachable.blobs != "0" {
            error make {msg: $"the copy holds ($now | to nuon), not ($was.live | to nuon) live"}
        }
        let before = types $src
        let got = types $dest
        if $before != $got {
            error make {msg: $"permanodes by type differ:\n($before | to nuon)\n($got | to nuon)"}
        }
        print ($got | transpose type permanodes)
        true
    } catch {|e|
        print -e $e.msg
        false
    }
    for u in [perkeep-collect-src perkeep-collect-dest] {
        try { systemctl --user stop $u }
    }
    if $ok {
        let old = $state | path join $"var.(date now | format date '%Y%m%dT%H%M%S')"
        mv $var $old
        mv $new $var
        print $"collected; the old store is ($old)"
    } else {
        rm -r $new
        print -e "nothing changed; the store is as it was"
    }
    if $unit != "" { systemctl --user start $unit ...$bound }
    if not $ok { exit 1 }
}

# A perkeepd on the config, as a transient user unit, once it answers.
def serve [bin: path, config: path, listen: string, work: path] {
    let name = $"perkeep-collect-(if ($config | str ends-with src.json) { 'src' } else { 'dest' })"
    (systemd-run --user --collect --quiet $"--unit=($name)"
        $"--setenv=CAMLI_VAR_DIR=($work | path join var)"
        $"--setenv=PERKEEP_CACHE_DIR=($work | path join cache)"
        ($bin | path join perkeepd) -configfile $config -listen $listen -openbrowser=false)
    for _ in 1..300 {
        let up = try {
            http get -H {Accept: text/x-camli-configuration} $"http://($listen)/" | ignore
            true
        } catch { false }
        if $up { return }
        sleep 1sec
    }
    error make {msg: $"($name) did not answer on ($listen)"}
}

# How many live permanodes of each camliNodeType the server holds.
def types [listen: string] {
    let search = $"http://($listen)/my-search/camli/search"
    let all = http post -t application/json $"($search)/query" {constraint: {camliType: permanode}, limit: -1} | from json
    let refs = $all.blobs? | default [] | get blob
    let kinds = $refs | chunks 1000 | each {|batch|
        let meta = (http post -t application/json $"($search)/describe" {blobrefs: $batch} | from json).meta
        $batch | each {|r| $meta | get -o $r | get -o permanode.attr.camliNodeType.0 | default "" }
    } | flatten | uniq | where $it != ""
    $kinds | each {|k|
        let found = http post -t application/json $"($search)/query" {constraint: {permanode: {attr: camliNodeType, value: $k}}, limit: -1} | from json
        {($k): ($found.blobs? | default [] | length)}
    } | reduce -f {} {|it, acc| $acc | merge $it } | sort
}

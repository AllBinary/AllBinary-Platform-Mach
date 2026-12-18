#!/usr/bin/env bash

# Own converter and runtime (2026-12): the Mach files come from the Mach converter's own XSL (converter/mach), and the
# runtime class files in workmach J2SEForMachLibraryMachM are Mach source (the Goose route that first made them is retired).
# A project is one program: the hand written runtime, the Mach sources of the dependencies (META-INF/mach/src of their
# jars) and this project are copied to one tree and MachProgramGenerator writes jprogram.mach (the runtime, class ids,
# String literal vars, every file, method dispatchers, field accessors, stubs for classes of dependencies Maven does not
# add, which are reported, and with -clinits a main program that runs every static initializer). The generator reports
# missing classes, unresolved members and functions defined twice; any of them fails the module.
# Then (Mach integration s1, C3/Teal/Lobster check standard):
# 1. mach check (mach.exe, Mach 7) resolves and type checks the whole program: an unresolved name, a wrong argument count,
#    a type mismatch, a missing field or a syntax error is an error diagnostic and fails the module.
# 2. mach build links jprogram.exe against the UCRT and kernel32 only (no mach-std; the program defines mainCRTStartup).
# 3. jprogram.exe runs the static initializer of every class. A Java throwable an initializer leaves is reported
#    ("Mach static initializer X__clinit left exception ...") and the run goes on; a Mach run time error (crash, failed
#    run time check), System.exit, a non-zero exit or a timeout fails the module, and the LAST non-empty run line must be
#    exactly "Mach static initializers run: N (K left an exception)" with the N the generator printed ("to run").
# This project's sources are written to <output>/src.
# Arguments: source_dir output_dir object_dir dependency_dir runtime_dir compiler "flags" artifactId fail_on_error
# compiler: mach.exe; flags: mach check options (--report lines: one diagnostic per line)

set -uo pipefail

export PATH="/usr/local/bin:/usr/bin:/bin:$PATH"
export LC_ALL=C

source_dir="$(cygpath -u "$1")"
output_dir="$(cygpath -u "$2")"
object_dir="$(cygpath -u "$3")"
dependency_dir="$(cygpath -u "$4")"
runtime_dir="$(cygpath -u "$5")"
# MACH_EXE overrides the compiler of the pom
compiler="$(cygpath -u "${MACH_EXE:-$6}")"
read -r -a compiler_flags <<< "$7"
artifact="$8"
fail_on_error="${9:-true}"
# MACH_GENERATOR overrides the generator source (check probes of a scratch generator)
generator="${MACH_GENERATOR:-G:/mnt/bc/mydev/work/allbinary_src/JavaAsXmlToLanguageLibraryM/src/main/java/org/allbinary/converter/mach/MachProgramGenerator.java}"
# The import libraries of the UCRT and kernel32 (Windows 10 SDK)
ucrt_lib="${MACH_UCRT_LIB:-C:/Program Files (x86)/Windows Kits/10/Lib/10.0.26100.0/ucrt/x64}"
um_lib="${MACH_UM_LIB:-C:/Program Files (x86)/Windows Kits/10/Lib/10.0.26100.0/um/x64}"
# seconds the static initializer run may take
run_timeout="${MACH_RUN_TIMEOUT:-900}"

if [ ! -d "$source_dir" ]; then
    echo "No Mach sources: $source_dir"
    exit 0
fi
rm -rf "$output_dir" "$object_dir"
tree="$object_dir/tree"
mkdir -p "$output_dir/src" "$output_dir/modules/$artifact" "$tree"
cp -R "$source_dir/." "$output_dir/src/"
# The sources again under modules/<artifactId>: all dependency jars are unpacked into one folder, so a class two modules
# have (a platform variant and its No*/Null*/None* stub) is only told apart there
cp -R "$source_dir/." "$output_dir/modules/$artifact/"
cp -R "$runtime_dir/." "$tree/"
if [ -d "$dependency_dir/src" ]; then
    cp -R "$dependency_dir/src/." "$tree/"
fi
# A file more dependency modules have: the one of a module that is not a No*/Null*/None* stub, else the one with more
# functions (a superset satisfies code written against the smaller one), as for Goose
if [ -d "$dependency_dir/modules" ]; then
    perl -e '
        use strict;
        my ($modules, $target) = @ARGV;
        my %candidates;
        opendir(my $dir, $modules) or exit 0;
        my @names = sort grep { !/^\./ && -d "$modules/$_" } readdir($dir);
        closedir($dir);
        for my $module (@names) {
            my @stack = ("");
            while (@stack) {
                my $relative = shift @stack;
                my $path = $relative eq "" ? "$modules/$module" : "$modules/$module/$relative";
                if (-d $path) {
                    opendir(my $sub, $path) or next;
                    push @stack, map { $relative eq "" ? $_ : "$relative/$_" } grep { !/^\./ } readdir($sub);
                    closedir($sub);
                } elsif ($relative =~ /\.mach$/) {
                    push @{$candidates{$relative}}, $module;
                }
            }
        }
        sub stub { return $_[0] =~ /^(No|Null|None)[A-Z]/ ? 1 : 0; }
        sub members {
            my ($file) = @_;
            open(my $in, "<", $file) or return 0;
            my $count = 0;
            while (my $line = <$in>) { $count++ if $line =~ /^fun [A-Za-z_][A-Za-z0-9_]*\(/; }
            close($in);
            return $count;
        }
        for my $relative (sort keys %candidates) {
            my @list = @{$candidates{$relative}};
            next if @list < 2;
            my $best = $list[0];
            for my $module (@list[1..$#list]) {
                my ($a, $b) = (stub($best), stub($module));
                if ($a != $b) {
                    $best = $module if $a;
                } elsif (members("$modules/$module/$relative") > members("$modules/$best/$relative")) {
                    $best = $module;
                }
            }
            print "Mach duplicate file $relative: using $best (of @list)\n";
            system("cp", "$modules/$best/$relative", "$target/$relative");
        }
    ' "$dependency_dir/modules" "$tree"
fi
cp -R "$source_dir/." "$tree/"
echo "Mach files: $(find "$source_dir" -type f -name '*.mach' | wc -l)"

# A deep project folder plus a deep package can pass the Windows 260 character path limit, so the program is made in a
# short temporary copy of the tree
short_tree="$(mktemp -d /tmp/machXXXXXX)"
trap 'rm -rf "$short_tree"' EXIT
cp -R "$tree/." "$short_tree/"
cd "$short_tree" || exit 1
# java's output under the poms' Cygwin bash ends lines with CR LF: removed before any test (V integration lesson)
generated="$(java "$generator" . jprogram.mach -clinits | tr -d '\r')" || { echo "$generated"; echo "Mach build failed: $artifact (generator)" >&2; exit 1; }
echo "$generated" | grep -v -E '^Mach program: (same name interface|a class of another package)' | head -60
to_run_line="$(echo "$generated" | grep -E '^Mach static initializers to run: [0-9]+$' | tail -1)"
to_run="${to_run_line##* }"
if [ -z "$to_run_line" ]; then
    echo "Mach errors: the generator printed no \"Mach static initializers to run: N\" line"
    echo "Mach build failed: $artifact" >&2
    exit 1
fi
# The classes the program has, so an optional dependency adder adds only classes no file defines
grep -h -o -E "^# j(class|interface) [A-Za-z0-9_\$]+" -r --include='*.mach' . | while read -r _ _ name; do echo "$name"; done | sort -u > "$object_dir/defined.txt"
cp jprogram.mach "$object_dir/"

errors=0
# A class no file of the program defines, a member or virtual method no class of the program has, or a function two files
# define: the module fails
findings="$(echo "$generated" | grep -c -E '^Mach (missing class|unresolved|duplicate function):')"
errors=$((errors + findings))
# mach check resolves and type checks every function of the program; every error diagnostic counts
output="$(timeout 1800 "$compiler" check "${compiler_flags[@]}" jprogram.mach < /dev/null 2>&1 | tr -d '\r')"
status=$?
echo "$output" | grep -v -E 'severity=warning' | head -60
diagnostics="$(echo "$output" | grep -c -E 'severity=error|^error')"
echo "Mach check: exit $status, $diagnostics error diagnostics, $(echo "$output" | grep -c 'severity=warning') warnings"
if [ "$status" != "0" ] || [ "$diagnostics" != "0" ] || ! echo "$output" | grep -q -E 'outcome=success|^checked '; then
    errors=$((errors + 1))
fi
build_status=0
run_status=0
if [ "$errors" = "0" ]; then
    # mach build: the debug profile keeps Mach's run time checks; links against the UCRT and kernel32 only
    if [ "$to_run" -ge 1000 ]; then
        # Large Win64 modules exceed the object writer's memory budget in a single pass.
        # Every function is compiled, and the original entry still runs every initializer.
        builder="${MACH_OBJECT_BUILDER:-G:/mnt/bc/mydev/work/allbinary_src/LLMToolsJavaLibraryM/src/main/java/org/allbinary/llmtools/minispacewars/BuildMachDesktop.java}"
        linker="${MACH_LINKER:-C:/Program Files (x86)/Microsoft Visual Studio/18/BuildTools/VC/Tools/Llvm/x64/bin/lld-link.exe}"
        sdk="${ucrt_lib%/ucrt/x64}"
        build="$(timeout 1800 java -Xmx900m "$builder" jprogram.mach objects "$(cygpath -m "$compiler")" "$linker" "$sdk" - jprogram.exe 2>&1)"
        build_status=$?
    else
        build="$(timeout 1800 "$compiler" build jprogram.mach -L "$ucrt_lib" -L "$um_lib" -l ucrt -l kernel32 -o jprogram.exe < /dev/null 2>&1 | tr -d '\r')"
        build_status=$?
    fi
    # Mach 7.6.0's object writer (mink) puts each function in its own COFF sections and writes the regular COFF format
    # up to 65279 sections (bigobj above), but checks a symbol's section number against the signed 16 bit field, so a
    # program with about 32768..65279 sections fails with "mink did not write the object. value exceeds the width of its
    # field" (probed 12-11: the same program builds once padded past the bigobj limit). Then the program gets 25000
    # unused padding functions (each calls the one before, so each has its unwind sections) and is built once more. Only
    # this exact compiler message is retried; the program's own code is unchanged.
    if [ "$build_status" != "0" ] && echo "$build" | grep -q 'mink did not write the object. value exceeds the width of its field'; then
        echo "Mach build: COFF section number limit of mach 7.6.0, building again with 25000 padding functions"
        perl -e 'print "# Mach build: padding past the regular COFF section limit (see build-cygwin.sh)\nfun jr_pad_0(n: i64) i64 {\n    ret n;\n}\n"; for my $i (1..25000) { my $p = $i - 1; print "fun jr_pad_$i(n: i64) i64 {\n    ret jr_pad_$p(n + 1);\n}\n"; }' >> jprogram.mach
        build="$(timeout 1800 "$compiler" build jprogram.mach -L "$ucrt_lib" -L "$um_lib" -l ucrt -l kernel32 -o jprogram.exe < /dev/null 2>&1 | tr -d '\r')"
        build_status=$?
    fi
    if [ "$build_status" != "0" ] || [ ! -f jprogram.exe ]; then
        echo "$build" | head -60
        echo "Mach errors: mach build exit $build_status"
        [ "$build_status" = "0" ] && build_status=1
    else
        # every static initializer (the last line says how many ran); a crash, System.exit or a timeout ends it early
        run="$(timeout "$run_timeout" ./jprogram.exe < /dev/null 2>&1 | tr -d '\r')"
        run_status=$?
        # every Java throwable report, then the last lines (Mach error, count line)
        echo "$run" | grep -E '^Mach static initializer .* left exception ' | head -2000
        echo "$run" | grep -v -E '^Mach static initializer .* left exception ' | tail -8
        last="$(echo "$run" | grep -v -E '^[[:space:]]*$' | tail -1)"
        if [ "$run_status" = "0" ] && ! [[ "$last" =~ ^Mach\ static\ initializers\ run:\ ${to_run}\ \([0-9]+\ left\ an\ exception\)$ ]]; then
            echo "Mach errors: the last run line is not \"Mach static initializers run: $to_run (K left an exception)\": $last"
            run_status=1
        fi
        [ "$run_status" != "0" ] && echo "Mach run failed: exit $run_status"
    fi
fi
if [ "$errors" = "0" ] && [ "$build_status" = "0" ] && [ "$run_status" = "0" ]; then
    echo "Mach checked: $artifact"
    exit 0
fi
echo "Mach errors: $errors (generator findings $findings, mach check exit $status, build exit $build_status, run exit $run_status)"
echo "Mach build failed: $artifact" >&2
if [ "$fail_on_error" = "true" ]; then
    exit 1
fi
exit 0

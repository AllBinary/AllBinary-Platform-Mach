#!/usr/bin/env bash

# Checks the Mach files the Mach converter generated. The Mach files are the Goose converter's output translated to
# Mach functions, so a project is one program like Goose: the hand written runtime, the Mach sources of the dependencies
# (META-INF/mach/src of their jars) and this project are copied to one tree and MachProgramGenerator writes jprogram.mach
# (the runtime, class ids, String literal vars, every file, method dispatchers, field accessors, and stubs for classes of
# dependencies Maven does not add, which are reported). The generator reports missing classes, unresolved members and
# functions defined twice. Then mach check (mach.exe, Mach 7) resolves and type checks the whole program: an unresolved
# name, a wrong argument count, a type mismatch, a missing field or a syntax error is an error diagnostic and fails the
# module. Nothing is built or run.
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
generator="G:/mnt/bc/mydev/work/allbinary_src/JavaAsXmlToLanguageLibraryM/src/main/java/org/allbinary/converter/mach/MachProgramGenerator.java"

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
generated="$(java "$generator" . jprogram.mach)" || { echo "$generated"; exit 1; }
echo "$generated" | grep -v -E '^Mach program: (same name interface|a class of another package)' | head -60
# The classes the program has, so an optional dependency adder adds only classes no file defines
grep -h -o -E "^# j(class|interface) [A-Za-z0-9_\$]+" -r --include='*.mach' . | sed 's/^.* //' | sort -u > "$object_dir/defined.txt"
cp jprogram.mach "$object_dir/"

errors=0
# A class no file of the program defines, a member or virtual method no class of the program has, or a function two files
# define: the module fails
findings="$(echo "$generated" | grep -c -E '^Mach (missing class|unresolved|duplicate function):')"
errors=$((errors + findings))
# mach check resolves and type checks every function of the program (nothing is built); every error diagnostic counts
output="$(timeout 1800 "$compiler" check "${compiler_flags[@]}" jprogram.mach < /dev/null 2>&1)"
status=$?
echo "$output" | grep -v -E 'severity=warning' | head -60
diagnostics="$(echo "$output" | grep -c -E 'severity=error|^error')"
echo "Mach check: exit $status, $diagnostics error diagnostics, $(echo "$output" | grep -c 'severity=warning') warnings"
if [ "$status" != "0" ] || [ "$diagnostics" != "0" ] || ! echo "$output" | grep -q -E 'outcome=success|^checked '; then
    errors=$((errors + 1))
fi
if [ "$errors" = "0" ]; then
    echo "Mach checked: $artifact"
    exit 0
fi
echo "Mach errors: $errors (generator findings $findings, mach exit $status)"
echo "Mach build failed: $artifact" >&2
if [ "$fail_on_error" = "true" ]; then
    exit 1
fi
exit 0

#!/usr/bin/env bash

# Checks, builds and runs the Wave files the Wave converter generated. The Wave files are the Goose converter's output
# translated to Wave, so a project is one program like Goose: the hand written runtime, the Wave sources of the
# dependencies (META-INF/wave/src of their jars) and this project are copied to one tree and WaveProgramGenerator writes
# jprogram.wave (the runtime, class ids, String literal statics, every file, method dispatchers, field accessors, and a
# main that runs the static initializer of every class; classes of dependencies Maven does not add, members no class has
# and functions defined twice are reported and fail the project). wavec build checks it (wavec check is an alias of
# build --emit=check, so the build runs the same full check: an unknown function or name, a wrong argument count, a
# pointer/str/void type error or a syntax error fails the project; every function of the program is checked, also the
# ones nothing calls), builds it (LLVM 21, MSVC link) and the program runs (a crash fails the project; an exception a
# static initializer leaves is printed and reset, as GNU Awk and C3, since Java throws there too).
# Scope (Tier 3, 2026-12-01): wavec 0.2.1 takes time growing faster than the square of the program (its lexer is
# quadratic in the text, its checker in the function count; 7500 functions took 28 minutes, root modules reach 23000), so
# (1) a program of more than 4500 defined functions keeps every function of this project's own files (reached or not),
# main with the static initializers of its own classes, and every function they reach, with rapid type analysis of the
# virtual calls: a method dispatcher case is kept only for classes the kept code instantiates (jnew/jr_throwNew; the own
# classes always count; the runtime has no reflection). The dependencies were checked in their own builds, as Tier 0-2
# languages compile a module's own sources against built dependencies; base and microemu programs are smaller, so they
# are checked whole. (2) wavec reads WaveProgramMinifier's copy jprogram_min.wave (no comments or indentation, short
# names; same lines, names in jprogram.names), and an error is shown with its jprogram.wave line.
# This project's sources are written to <output>/src.
# Arguments: source_dir output_dir object_dir dependency_dir runtime_dir compiler "flags" artifactId fail_on_error
# flags: wavec global options of the build (-O0). WAVEC_EXE in the environment overrides the compiler (wavec.exe can move).

set -uo pipefail

export PATH="/usr/local/bin:/usr/bin:/bin:$PATH"
export LC_ALL=C

source_dir="$(cygpath -u "$1")"
output_dir="$(cygpath -u "$2")"
object_dir="$(cygpath -u "$3")"
dependency_dir="$(cygpath -u "$4")"
runtime_dir="$(cygpath -u "$5")"
compiler="$(cygpath -u "${WAVEC_EXE:-$6}")"
read -r -a compiler_flags <<< "$7"
artifact="$8"
fail_on_error="${9:-true}"
generator="G:/mnt/bc/mydev/work/allbinary_src/JavaAsXmlToLanguageLibraryM/src/main/java/org/allbinary/converter/wave/WaveProgramGenerator.java"

if [ ! -d "$source_dir" ]; then
    echo "No Wave sources: $source_dir"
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
                } elsif ($relative =~ /\.wave$/) {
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
            print "Wave duplicate file $relative: using $best (of @list)\n";
            system("cp", "$modules/$best/$relative", "$target/$relative");
        }
    ' "$dependency_dir/modules" "$tree"
fi
cp -R "$source_dir/." "$tree/"
echo "Wave files: $(find "$source_dir" -type f -name '*.wave' | wc -l)"


# A deep project folder plus a deep package can pass the Windows 260 character path limit, so the program is made in a
# short temporary copy of the tree
short_tree="$(mktemp -d /tmp/waveXXXXXX)"
trap 'rm -rf "$short_tree"' EXIT
cp -R "$tree/." "$short_tree/"
cd "$short_tree" || exit 1
minifier="$(dirname "$generator")/WaveProgramMinifier.java"
generated="$(java "$generator" . jprogram.wave -clinits "-own=$(cygpath -m "$source_dir")")" || { echo "$generated"; exit 1; }
echo "$generated" | grep -v -E '^Wave program: (same name interface|a class of another package)' | head -60
# The classes the program has, so an optional dependency adder adds only classes no file defines
grep -h -o -E "^// j(class|interface) [A-Za-z0-9_\$]+" -r --include='*.wave' . | sed 's/^.* //' | sort -u > "$object_dir/defined.txt"
java "$minifier" jprogram.wave jprogram_min.wave jprogram.names || exit 1
cp jprogram.wave jprogram_min.wave jprogram.names "$object_dir/"

# A class no file of the program defines (an optional dependency of a dependency or a Java library class the runtime does
# not have), a member or virtual method no class has, or a function two files define: the project fails, so the dependency
# is added or the converter is fixed
errors="$(echo "$generated" | grep -c -E '^Wave (missing class|unresolved|duplicate function):')"
run_status=0
status=0
if [ "$errors" = "0" ]; then
    # wavec build: the full check of the program (any error fails the project), then the build (a distinctive executable
    # name in the temporary tree) and a run: it sets up the runtime and runs the static initializers
    exe="allbinary_wave_${artifact}_clinits"
    output="$(timeout 3600 "$compiler" "${compiler_flags[@]}" build jprogram_min.wave -o "$exe.exe" < /dev/null 2>&1 | sed 's/\x1b\[[0-9;]*m//g')"
    status=${PIPESTATUS[0]}
    # An error names a jprogram_min.wave line: the same line of jprogram.wave is shown with it
    echo "$output" | grep -A8 -E '^error' | head -120 | while IFS= read -r line; do
        echo "$line"
        number="$(echo "$line" | sed -n 's/^ *--> jprogram_min\.wave:\([0-9]*\):.*/\1/p')"
        [ -n "$number" ] && echo "  jprogram.wave line $number: $(sed -n "${number}p" jprogram.wave | cut -c1-400)"
    done
    diagnostics="$(echo "$output" | grep -c -E '^error')"
    echo "Wave check: exit $status, $diagnostics error diagnostics (wavec build)"
    if [ "$status" != "0" ] || [ "$diagnostics" != "0" ] || [ ! -f "$exe.exe" ]; then
        errors=$((errors + 1))
        echo "Wave build failed: exit $status"
    else
        run="$(timeout 120 "./$exe.exe" < /dev/null 2>&1)"
        run_status=$?
        echo "$run" | tail -5
        [ "$run_status" != "0" ] && echo "Wave run failed: exit $run_status"
    fi
fi
if [ "$errors" = "0" ] && [ "$run_status" = "0" ]; then
    echo "Wave compiled: $artifact"
    exit 0
fi
echo "Wave errors: $errors (wavec build exit $status, run exit $run_status)"
echo "Wave build failed: $artifact" >&2
if [ "$fail_on_error" = "true" ]; then
    exit 1
fi
exit 0

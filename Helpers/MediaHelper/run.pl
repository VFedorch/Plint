#!/usr/bin/perl
# run.pl — DynaLoader bootstrap for libMediaHelper.dylib.
#
# Usage:
#   /usr/bin/perl run.pl <path-to-dylib> <mode>
#
# Modes:
#   loop   — register for Now Playing notifications, stream NDJSON to stdout.
#            Commands may be sent via stdin (play/pause/next/prev/seek N/quit).
#   cmd    — read commands from stdin only, no streaming.
#   test   — bootstrap symbols, print which loaded, exit 0/1.
#
# This file MUST be run by Apple-signed /usr/bin/perl. That's the whole point —
# perl is a platform binary whose entitlements pass macOS's MediaRemote
# private-API gate, while our own app's signature would not.

use strict;
use warnings;
use DynaLoader;

my ($dylib, $mode) = @ARGV;
die "usage: $0 <dylib> <loop|cmd|test>\n" unless $dylib && $mode;
die "dylib not found: $dylib\n" unless -f $dylib;

# Load the dylib into perl's address space.
my $libref = DynaLoader::dl_load_file($dylib, 0)
    or die "dl_load_file failed: " . DynaLoader::dl_error() . "\n";

# Install each exported C function as a perl sub.
for my $sym (qw(bootstrap loop cmd_loop cmd_dispatch)) {
    my $addr = DynaLoader::dl_find_symbol($libref, $sym)
        or die "dl_find_symbol '$sym' failed: " . DynaLoader::dl_error() . "\n";
    DynaLoader::dl_install_xsub("main::$sym", $addr);
}

bootstrap();

if    ($mode eq 'loop') { loop(); }
elsif ($mode eq 'cmd')  { cmd_loop(); }
elsif ($mode eq 'test') { print STDERR "[RUNPL] bootstrap ok\n"; exit 0; }
else                    { die "unknown mode: $mode\n"; }

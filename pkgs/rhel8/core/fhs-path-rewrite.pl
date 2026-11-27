# Rewrite build-prefix references (/nix/store/<hash>-<name>[/<suffix>]) to
# the FHS directory holding the same files in the exported hierarchy.  The
# suffix only matches a whole path component.  Binary files keep their
# length by padding with '/', so no ELF section or archive member moves;
# text files receive the plain FHS path.  An unsuffixed prefix maps to
# /usr.  FHS_LIBDIR selects the target of a bare /lib suffix (32-bit ELF
# objects use /usr/lib).  Run with: perl -0777 -pi fhs-path-rewrite.pl <files>.
use strict;
use warnings;

my %fhs = (
  "usr/lib64" => "/usr/lib64",
  "lib64" => "/usr/lib64",
  "usr/lib" => "/usr/lib",
  "lib" => $ENV{FHS_LIBDIR} // "/usr/lib64",
  "libexec" => "/usr/libexec",
  "share" => "/usr/share",
  "include" => "/usr/include",
  "" => "/usr",
);
my $binary = /\x00/;
s{/nix/store/[0-9a-z]{32}-[^/\x00:\n"' ]+(?:/(usr/lib64|usr/lib|libexec|lib64|lib|share|include)(?![\w.+-]))?}{
  my $new = $fhs{$1 // ""};
  my $padding = length($&) - length($new);
  die "FHS replacement is longer than build path: $&\n" if $padding < 0;
  $binary ? $new . ("/" x $padding) : $new;
}ge;

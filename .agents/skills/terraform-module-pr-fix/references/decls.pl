# decls.pl: what a set of .tf files declares, read as data for fix-run.sh (write-path.md, Removals,
# Wrapper Inputs and Already in the Pull Request). It runs nothing and evaluates nothing.
#
#   perl decls.pl list <file>                 "<address>\t<default>" per declaration, sorted by the caller
#   perl decls.pl changed <pinned> <judged>   one pattern per declaration of pinned the judged file dropped or
#                                             changed other than by added lines
#   perl decls.pl code <pinned> <judged>      "same" when both hold the same blocks, comments and order aside, else "differs"
#   perl decls.pl same <kind> <judged> <pinned> <line> <patterns file>   "same" or "differs": kind is code (the
#                                             top-level block that holds the line) or whole (the file)
#
# Exit 3: a file this reader cannot read, such as an unclosed block. The caller refuses then.
use strict; use warnings;

sub slurp { open(my $h, "<:raw", $_[0]) or exit 3; local $/; my $s = <$h>; return defined $s ? $s : "" }

# The top-level blocks of a file: {s, e: first and last line; clean: the text of each line with its
# comments removed; nest: the nesting at the start of each line}. undef when the file does not close.
sub blocks {
  my ($s) = @_;
  my (@st, @clean, @nest, @raw); my ($p, $n, $c, $com) = (0, length $s, "", 0);
  push @nest, 0;
  while ($p < $n) {
    my $ch = substr($s, $p, 1);
    if ($ch eq "\n") {
      return undef if @st && $st[-1] eq "s"; # a quoted string never spans lines
      push @clean, $c; $c = ""; push @nest, scalar(@st) + $com; $p++; next;
    }
    if ($com) { if (substr($s, $p, 2) eq "*/") { $com = 0; $p += 2 } else { $p++ } next }
    if (@st && $st[-1] eq "s") {
      if ($ch eq "\\") { $c .= substr($s, $p, 2); $p += 2; next }
      my $c3 = substr($s, $p, 3);
      if ($c3 eq "\$\${" || $c3 eq "%%{") { $c .= $c3; $p += 3; next }
      my $c2 = substr($s, $p, 2);
      if ($c2 eq "\${" || $c2 eq "%{") { push @st, "i"; $c .= $c2; $p += 2; next }
      pop @st if $ch eq "\""; $c .= $ch; $p++; next;
    }
    my $c2 = substr($s, $p, 2);
    if ($ch eq "#" || $c2 eq "//") { $p++ while $p < $n && substr($s, $p, 1) ne "\n"; next }
    if ($c2 eq "/*") { $com = 1; $c .= " "; $p += 2; next }
    if ($c2 eq "<<") {
      pos($s) = $p;
      if ($s =~ /\G<<-?([A-Za-z_][A-Za-z0-9_-]*)[ \t]*\r?\n/gc) {
        my ($id, $q) = ($1, pos($s));
        my ($first) = substr($s, $p, $q - $p) =~ /^([^\n]*)/;
        push @clean, $c . $first; $c = ""; push @nest, scalar(@st) + 1; $p = $q; my $closed = 0;
        while ($p < $n) {
          my $e = index($s, "\n", $p); my $l = $e < 0 ? substr($s, $p) : substr($s, $p, $e - $p);
          if ($l =~ /^[ \t]*\Q$id\E[ \t]*\r?$/) { $c = $l; $p += length $l; $closed = 1; last }
          return undef if $e < 0;
          push @clean, $l; push @nest, scalar(@st) + 1; $p = $e + 1;
        }
        return undef unless $closed;
        next;
      }
    }
    if ($ch eq "\"") { push @st, "s" }
    elsif ($ch eq "{" || $ch eq "[" || $ch eq "(") { push @st, $ch }
    elsif ($ch eq "}") { return undef unless @st && $st[-1] =~ /^[{i]$/; pop @st }
    elsif ($ch eq "]") { return undef unless @st && $st[-1] eq "["; pop @st }
    elsif ($ch eq ")") { return undef unless @st && $st[-1] eq "("; pop @st }
    $c .= $ch; $p++;
  }
  return undef if @st || $com;
  push @clean, $c if length $c || $n == 0 || substr($s, -1) ne "\n";
  push @nest, 0;
  @raw = split /(?<=\n)/, $s;
  my @b; my $i = 0;
  while ($i < @clean) {
    if ($nest[$i] || $clean[$i] !~ /\S/) { $i++; next }
    my $e = $i; $e++ while $e < $#clean && $nest[$e + 1];
    push @b, {s => $i, e => $e}; $i = $e + 1;
  }
  return {b => \@b, clean => \@clean, nest => \@nest, raw => \@raw};
}
sub squash { my $t = join(" ", @_); $t =~ s/\s+/ /g; $t =~ s/^ | $//g; return $t }

# The attributes of a block at its own depth: [name, first line, last line].
sub attrs {
  my ($f, $b) = @_; my @a; my $base = 1;
  for (my $i = $b->{s} + 1; $i <= $b->{e}; $i++) {
    next unless $f->{nest}[$i] == $base && $f->{clean}[$i] =~ /^\s*([A-Za-z_][\w-]*)\s*=(?!=)/;
    my ($name, $e) = ($1, $i); $e++ while $e < $b->{e} && $f->{nest}[$e + 1] > $base;
    push @a, [$name, $i, $e]; $i = $e;
  }
  return @a;
}

# The declarations of a file: {address, default, code, pattern}. locals gives one per local.
sub decls {
  my ($f) = @_; my @d;
  for my $b (@{$f->{b}}) {
    my $h = $f->{clean}[$b->{s}];
    my ($kind, $rest) = $h =~ /^\s*([A-Za-z_][\w-]*)((?:\s*(?:"[^"]*"|\s[A-Za-z_][\w-]*))*)\s*\{/ or next;
    my @l = map { s/^"|"$//gr } $rest =~ /"[^"]*"|[A-Za-z_][\w-]*/g;
    my @code = grep { length } map { squash($_) } @{$f->{clean}}[$b->{s} .. $b->{e}];
    if ($kind eq "locals") {
      my @a = attrs($f, $b);
      @a = (map { [$_, $b->{s}, $b->{e}] } $h =~ /([A-Za-z_][\w-]*)\s*=(?!=)/g) if $b->{s} == $b->{e};
      push @d, {local => 1, code => [grep { length } map { squash($_) } @{$f->{clean}}[$_->[1] .. $_->[2]]], pattern => "\\blocal\\.\Q$_->[0]\E(?![\\w-])", address => "local.$_->[0]"} for @a;
      next;
    }
    my %want = (resource => 2, data => 2, ephemeral => 2, action => 2, variable => 1, output => 1, module => 1);
    next unless $want{$kind} && @l == $want{$kind};
    exit 3 if grep { !/^[A-Za-z0-9_-]+$/ } @l;
    my $def = "";
    if ($kind eq "variable") {
      my ($a) = grep { $_->[0] eq "default" } attrs($f, $b);
      if ($a) { $def = squash(@{$f->{clean}}[$a->[1] .. $a->[2]]) }
      elsif ($b->{s} == $b->{e} && $h =~ /\{\s*(default\s*=.*)\}/) { $def = squash($1) }
    }
    # A variable or an output is named by its bare name in a caller, a wrapper and a README row.
    my $ref = $kind eq "resource" ? "\\b\Q$l[0]\E\\.\Q$l[1]\E(?![\\w-])" : $kind =~ /^(variable|output)$/ ? "(?<![\\w-])\Q$l[0]\E(?![\\w-])"
      : "\\b$kind\\." . join("\\.", map { quotemeta } @l) . "(?![\\w-])";
    push @d, {address => join(".", $kind, @l), default => $def, code => \@code, pattern => $ref};
  }
  return @d;
}
sub kept { my ($a, $b) = @_; my $j = 0; for my $x (@$a) { $j++ while $j < @$b && $b->[$j] ne $x; return 0 if $j >= @$b; $j++ } return 1 }

my ($cmd, @a) = @ARGV;
if ($cmd eq "list") {
  my $f = blocks(slurp($a[0])) or exit 3;
  print "$_->{address}\t$_->{default}\n" for grep { !$_->{local} } decls($f);
} elsif ($cmd eq "changed") {
  my ($p, $j) = map { blocks(slurp($_)) or exit 3 } @a[0, 1];
  my %j; push @{$j{$_->{address}}}, $_->{code} for decls($j);
  for my $d (decls($p)) { print "$d->{pattern}\n" unless grep { kept($d->{code}, $_) } @{$j{$d->{address}} || []} }
} elsif ($cmd eq "code") {
  my ($p, $j) = map { my $f = blocks(slurp($_)) or exit 3;
    join "\0", sort map { my $b = $_; join "\n", grep { length } map { squash($_) } @{$f->{clean}}[$b->{s} .. $b->{e}] } @{$f->{b}} } @a[0, 1];
  print $p eq $j ? "same\n" : "differs\n";
} elsif ($cmd eq "same") {
  my ($kind, $jf, $pf, $line, $names) = @a;
  my ($js, $ps) = (slurp($jf), slurp($pf)); my $span;
  if ($kind eq "code") {
    my ($j, $p) = (blocks($js), blocks($ps)); $j && $p or do { print "differs\n"; exit 0 };
    # The block that holds the line, or the one below a line between blocks.
    my ($b) = grep { $_->{e} >= $line - 1 } @{$j->{b}};
    if (!$b || $line < 1 || $line > @{$j->{raw}}) { print "differs\n"; exit 0 }
    # The raw lines that hold code. A line that holds only a comment or nothing may go, never come.
    my $code = sub { my ($f, $x) = @_; join "", map { $f->{raw}[$_] } grep { $f->{clean}[$_] =~ /\S/ } $x->{s} .. $x->{e} };
    $span = $code->($j, $b);
    my ($nj, $np) = map { my $f = $_; scalar grep { $code->($f, $_) eq $span } @{$f->{b}} } $j, $p;
    my $top = $b->{s}; $top-- while $top > 0 && !$j->{nest}[$top - 1] && $j->{clean}[$top - 1] !~ /\S/ && $j->{raw}[$top - 1] =~ /\S/;
    my %pl = map { $_ => 1 } @{$p->{raw}};
    my $added = grep { !$pl{$_} } @{$j->{raw}}[$top .. $b->{e}];
    if (!$np || $np < $nj || $added) { print "differs\n"; exit 0 }
  } else {
    if ($js ne $ps) { print "differs\n"; exit 0 }
    $span = $js;
  }
  for my $re (split /\n/, slurp($names)) { if ($span =~ /$re/) { print "differs\n"; exit 0 } }
  print "same\n";
} else { exit 2 }

#!/usr/bin/perl
# A second reading of "Which Decision Is in Force" and "Decisions" in the pull request fix skill's write-path.md, written
# from that text and not from fix-run.jq. It makes random runs and says what holds after each step, for t_prop of
# tests/pr-fix-test.sh to hold the library to.
# Usage: answers-model.pl <runs> <events file> <expected file>
# An event, one JSON object per line: review (every finding, some not to edit for, which closes the round before it),
# round (what it said on its items; done when its work is in the tree, else refused, for addresses or not), answer, and
# stop (a compare that wrote what its findings took over and ended before its review counted).
use strict; use warnings; use JSON::PP;
my ($runs, $evf, $exf) = @ARGV; my $js = JSON::PP->new->canonical;
open my $ev, '>', $evf or die; open my $ex, '>', $exf or die;
my $seed; sub rnd { $seed = ($seed * 1103515245 + 12345) % 2147483648; int($seed / 65536) % $_[0] }
my @BLOCK = ('', 'variable "A"', 'variable "B"'); my @ADDR = ('a.x', 'a.y');
for my $run (1 .. $runs) {
  $seed = $run * 7919 + 17;
  my ($t, $basis, $open_round) = (0, 0, 0);   # rounds started, the last reviewed round, a round that waits for its review
  my (@reviews, @now, @answers, @said, %gone, %closed);
  my %find;                                   # id: the finding or comment
  my $n = 0; my $step = 0;
  my $emit = sub { print $ev $js->encode({run => $run, step => $step, @_}), "\n" };
  my $key = sub { my $f = $find{$_[0]}; $f->{rule} ? "$f->{rule}|$f->{file}|$f->{block}" : '' };
  my $named = sub { my $f = $find{$_[0]}; $f->{rule} && $f->{block} ne '' };
  my $same_rule = sub { my ($x, $y) = map $find{$_}, @_; $x->{rule} && $y->{rule} && $x->{rule} eq $y->{rule} && $x->{file} eq $y->{file} };
  # A finding is the ids it had, named by the first: %first says which finding a later id is.
  my %first; my $f_of = sub { $first{$_[0]} // $_[0] };
  # An answer is on one finding. The one that stands there is the last.
  my $stands = sub { my $f = $f_of->($_[0]); my @a = grep { $_->{on} eq $f } @answers; $a[-1] };
  # An address may go when the last answer that names it says so.
  my $may = sub { my $x = shift; my $v = 0; for my $a (@answers) { $v = 1 if grep { $_ eq $x } @{$a->{remove}}; $v = 0 if grep { $_ eq $x } @{$a->{keep}} } $v };
  # What an answer still lets go: what no later answer keeps.
  my $lets = sub { my $a = shift; grep { my $x = $_; !grep { $_->{n} > $a->{n} && grep { $_ eq $x } @{$_->{keep}} } @answers } @{$a->{remove}} };
  # Carried out: the tree lost an address it let go, or a round whose work is in the tree applied its finding after it.
  my $did = sub { my $a = shift; (grep { $gone{$_} } @{$a->{remove}}) || grep { $_->{done} && $_->{say} eq 'apply' && $_->{round} > $a->{t} && $f_of->($_->{id}) eq $a->{on} } @said };
  my $question = sub { my $q = shift;         # a row of a round that waits for the user: until an answer on its own finding
    my $asks = $q->{say} =~ /^(needs-decision|unclear)$/ || (!$q->{done} && $q->{say} eq 'apply' && grep { !$may->($_) } @{$q->{refused}});
    $asks && !grep { $_->{t} >= $q->{round} && $_->{on} eq $f_of->($q->{id}) } @answers };
  # The id a finding has in the last review, if any. An answer that was carried out is not changed, but on words nobody answered.
  my $here = sub { my $f = shift; my @i = grep { $f_of->($_->{id}) eq $f } @now; $i[0] ? $i[0]{id} : undef };
  my $settled = sub { my $a = shift; my $h = $here->($a->{on}); $a && $did->($a) && !(defined $h && $find{$h}{text} ne $find{$a->{item}}{text}) };
  my $few = $run % 2;                         # every other run has reviews of one or two findings, so blocks seldom repeat
  my $review = sub { my ($first) = @_;
    my @f = map { $n++; my $w = rnd(3); my $like = !$first && @reviews && @{$reviews[-1]} && rnd(4) ? $reviews[-1][rnd(scalar @{$reviews[-1]})] : undef;   # most repeat one of the review before
      my $x = $like ? {map { $_ => $like->{$_} } qw(rule file block text)}
        : {rule => rnd(6) ? 'r.x' : 'r.y', file => rnd(8) ? 'main.tf' : 'b.tf', block => $BLOCK[(0, 1, 1, 1, 2, 2)[rnd(6)]]};
      $x->{text} = "w$w" . ($w == 2 ? "\nFix: needs decision: a or b" : '') if !$like || rnd(2);
      +{%$x, id => "F$n", edit => ($first || rnd(5)) ? JSON::PP::true : JSON::PP::false, removes => rnd(8) ? undef : 'a.x'} } 1 .. ($few ? 1 + rnd(2) : rnd(4) + ($first ? 1 : 0));
    # Now and then the words an answer was given on and those it went on to come back together, one of them not to edit for.
    my @two = $first ? () : grep { keys %{$_->{words}} > 1 } map { $stands->($_) } sort keys %{{map { $_->{on} => 1 } @answers}};
    if (@two && rnd(2)) { my $a = $two[rnd(scalar @two)]; my $no = rnd(3); my $of = $find{$a->{item}}; my $j = 0; @f = ();
      for my $w ((sort keys %{$a->{words}})[0, 1]) { $n++; push @f, {(map { $_ => $of->{$_} } qw(rule file block)), text => $w, id => "F$n", edit => $j++ == $no ? JSON::PP::false : JSON::PP::true, removes => undef} } }
    $find{$_->{id}} = $_ for @f; \@f };
  my $twice = sub { my ($k) = @_; for my $r (@reviews) { my $c = grep { $key->($_->{id}) eq $k } @$r; return 1 if $c > 1 } 0 };
  my $words_twice = sub { my ($k, $w) = @_; for my $r (@reviews) { return 1 if 1 < grep { $key->($_->{id}) eq $k && $_->{text} eq $w } @$r } 0 };
  my $check = sub { my ($what) = @_; my @out;
    for my $i (@now) { my $id = $i->{id}; my $a = $stands->($id);
      my @own = grep { $f_of->($_->{id}) eq $f_of->($id) } @said;
      # What a round left open on a finding this review no longer has, of the rule and file: shown while no answer stands here,
      # when the block is the same, one names none, or no finding of this review is on that block.
      my %cur = map { $f_of->($_->{id}) => 1 } @now;
      my @other = $a || !$i->{rule} ? () : grep { my $q = $_; !$cur{$f_of->($q->{id})} && $same_rule->($q->{id}, $id) && $question->($q)
        && (!$named->($q->{id}) || $key->($q->{id}) eq $key->($id) || !grep { $_->{rule} && $key->($_->{id}) eq $key->($q->{id}) } @now) } @said;
      # An answer of an earlier review on the rule and file makes every other finding there a question.
      my @before = $a || !$i->{rule} ? () : grep { $_->{basis} < $basis && $same_rule->($_->{item}, $id) } @answers;
      # Offered: the last of them, but one given on these very words first.
      my @bsame = grep { $key->($_->{item}) eq $key->($id) && $find{$_->{item}}{text} eq $i->{text} } @before;
      # An item a round left to a person stays a person's until the user says that no input changes, and is again once a round spoke after that.
      my $person = (grep { $_->{why} eq 'wrapper-inputs' } @own) && !($a && $a->{inputs} && !grep { $_->{round} > $a->{t} } @own);
      my $open = (grep { $question->($_) } @own, @other) || @before || (!$a && $i->{rule} && ($i->{text} =~ /needs decision:/ || $i->{removes}));
      push @out, join ' ', $id, $a ? $a->{choice} : '-', $open ? 'open' : '-', $person ? 'person' : '-', @before ? ($bsame[-1] // $before[-1])->{choice} : '-', join(',', sort map { $_->{id} } @other) || '-' }
    print $ex "$run.$step $what | ", join('; ', sort @out), ' | ', join(' ', grep { $may->($_) } @ADDR), "\n" };
  my $f = $review->(1); $emit->(do => 'review', round => 0, findings => $f); push @reviews, $f; @now = (@$f, map { $n++; $find{"C$n"} = {id => "C$n", rule => '', text => 'c'} } 1 .. rnd(3));
  $emit->(do => 'comments', ids => [map { $_->{id} } grep { !$_->{rule} } @now]); $check->('review');
  for (1 .. 16) { $step++; my $e = rnd(10);
    if ($open_round && $e < 5) {              # the review of the round that is done: from here on it counts
      my $f = $review->(0); $emit->(do => 'review', round => $open_round, findings => $f);
      $_->{counted} = 1 for grep { $_->{round} == $open_round } @said;
      for my $q (grep { $_->{round} == $open_round } @said) { $closed{$q->{id}} = 1 if $q->{say} =~ /^(apply|already-addressed|duplicate|reject|out-of-scope|no-request)$/ }
      my @c = grep { !$_->{rule} && !$closed{$_->{id}} } values %find; push @reviews, $f; $basis = $open_round; $open_round = 0;
      # Come again: an answered finding with this rule, file and block; once a review held two there, only with words the
      # answer was given on or went on to, and never when a review held those words there twice. One answer, one finding.
      my (%by, %to);
      # The whole review competes; an answer that found its one finding goes on only when a round may edit for that one.
      for my $x (@$f) { my $k = $key->($x->{id}); next if !$named->($x->{id}) || $words_twice->($k, $x->{text});
        my %on = map { $_->{on} => 1 } @answers; my @a = grep { $key->($_->{item}) eq $k } map { $stands->($_) } sort keys %on;
        @a = grep { $_->{words}{$x->{text}} } @a if $twice->($k);
        if (@a == 1) { $by{$x->{id}} = $a[0]; $to{$a[0]{on}}++ } }
      for my $x (sort keys %by) { my $a = $by{$x}; next if $to{$a->{on}} > 1 || !$find{$x}{edit}; $first{$x} = $a->{on}; $a->{words}{$find{$x}{text}} = 1; $a->{last} = $x }
      @now = ((grep { $_->{edit} } @$f), sort { $a->{id} cmp $b->{id} } @c); $check->('review');
    } elsif ($open_round && $e == 5) {        # a stop: what it wrote speaks of nothing
      $emit->(do => 'stop', round => $open_round + 0.5, findings => $review->(0)); $check->('stop');
    } elsif (!$open_round && $e < 5) {        # a round
      next if !@now; $t++; my $done = rnd(3) ? 1 : 0; my @no = $done ? () : grep { rnd(2) && !$may->($_) } @ADDR; my @rows;
      for my $i (@now) { next if rnd(4) == 0; my $c = !$i->{rule};
        my $say = (qw(apply reject needs-decision unclear already-addressed out-of-scope apply needs-decision), $c ? 'no-request' : 'duplicate')[rnd(9)];
        my $why = $say eq 'needs-decision' && !rnd(3) ? 'wrapper-inputs' : '';
        push @rows, {id => $i->{id}, say => $say, why => $why, round => $t, done => $done, refused => \@no} }
      push @said, @rows; my @lost = $done ? grep { !rnd(3) && $may->($_) && !$gone{$_} } @ADDR : (); $gone{$_} = 1 for @lost;
      $emit->(do => 'round', round => $t, done => $done ? JSON::PP::true : JSON::PP::false, rows => [map { {id => $_->{id}, decision => $_->{say}, reason => $_->{why} || undef} } @rows], refused => \@no, lost => \@lost);
      $open_round = $t if $done; $check->('round');
    } else {                                  # an answer of the user, sometimes on an id an earlier review showed, or none
      my @ids = map { $_->{id} } @now; my $pick = rnd(4);
      # Of the ids with an answer, those whose answer a finding of the last review holds, or any.
      if ($pick < 3) { my @s = grep { $stands->($_) } keys %find; @s = grep { my $h = $here->($f_of->($_)); defined $h && $h ne $_ } @s if $pick; @ids = @s if @s }
      next if !@ids; @ids = sort @ids; my $id = $ids[rnd(scalar @ids)]; my (@rm, @kp, @also);
      for my $x (@ADDR) { my $k = rnd(6); push @rm, $x if $k == 0; push @kp, $x if $k == 1 } my @mates = rnd(8) ? grep { $_ ne $id && $named->($id) && $key->($_) eq $key->($id) && $stands->($_) } sort keys %find : sort keys %find;
      push @also, $mates[rnd(scalar @mates)] if @mates && !rnd(3);
      my $keepin = rnd(3) ? 0 : 1; my $c = "c$step";
      if (rnd(2) and my $s = $stands->($id)) { for my $x ($lets->($s)) { push @kp, $x if !grep { $_ eq $x } @rm, @kp } }   # name what the first answer lets go, as the rule asks
      $emit->(do => 'answer', id => $id, choice => $c, remove => \@rm, keep => \@kp, also => \@also, inputs => $keepin ? JSON::PP::true : JSON::PP::false);
      my $me = $f_of->($id); my $old = $stands->($id); my $on = $here->($me); my $why = '';
      # Any id the finding had names it. It needs a finding of the last review; and once a round worked on the finding, its id there.
      $why = 'refused' if (grep { $gone{$_} } @rm, @kp) || !defined $on || ($old && ($settled->($old) || ($on ne $id && $did->($old))));
      if (!$why) { my %on = map { $_->{on} => 1 } @answers;
        my @near = $named->($on) ? grep { $_->{on} ne $me && $key->($_->{item}) eq $key->($on) } map { $stands->($_) } sort keys %on : ();
        my %want = map { $f_of->($_) => 1 } @also; my @too = sort { $a->{n} <=> $b->{n} } grep { $want{$_->{on}} } @near; my @beside = sort { $a->{n} <=> $b->{n} } grep { !$want{$_->{on}} } @near;
        for my $f (keys %want) { $why = 'refused' if !grep { $_->{on} eq $f } @near, $old // () }
        for my $a (@too, $old // ()) { $why = 'refused' if $settled->($a) && $a != ($old // 0); for my $x ($lets->($a)) { $why = 'refused' if !$gone{$x} && !grep { $_ eq $x } @rm, @kp } }
        # One entry for each finding, with its own id and the words it had last.
        if (!$why) { my @e = ([$me, $on], map { [$_->{on}, $_->{last}] } @too); my $n0 = @answers;
          push @answers, {n => scalar @answers, t => $t, basis => $basis, on => $_->[0], item => $_->[1], last => $_->[1], choice => $c, remove => \@rm, keep => \@kp, inputs => $keepin, words => {$find{$_->[1]}{text} => 1}} for @e;
          $why = join ' ', 'on', (map { $_->[1] } @e), 'beside', map { $_->{choice} } @beside } }
      $check->($why);
    } } }

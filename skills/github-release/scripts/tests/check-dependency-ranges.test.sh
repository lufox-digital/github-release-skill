#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: Lufox Digital GmbH
# Self-test for check-dependency-ranges.py and its item in
# validate-pre-release.sh.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/../check-dependency-ranges.py"
fail=0
ran=0

check() { # check <name> <expected> <actual>
  ran=$((ran + 1))
  if [[ "$2" == "$3" ]]; then printf 'ok   - %s\n' "$1"
  else printf 'FAIL - %s\n       expected: [%s]\n       actual:   [%s]\n' "$1" "$2" "$3"; fail=1; fi
}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work" || exit 1
mkdir -p Documentation/Changelog Documentation/Adr

declare_range() { # declare_range <composer range> [emconf range]
  printf '{"require":{"php":"^8.2","typo3/cms-core":"^13.4 || ^14.3","acme/big-thing":"%s"}}\n' "$1" >composer.json
  rm -f ext_emconf.php
  [[ -z "${2:-}" ]] || printf "<?php\n\$EM_CONF[\$_EXTKEY] = ['constraints' => ['depends' => ['typo3' => '13.4.0-14.3.99', 'big_thing' => '%s'], 'conflicts' => ['big_thing' => '1.0.0-1.2.0']]];\n" "$2" >ext_emconf.php
}
says() { # says <README line>; prints "rc compared differences"
  printf '%s\n' "$1" >README.md
  local out rc=0
  out=$(python3 "$SCRIPT" 2>&1) || rc=$?
  printf '%s %s' "$rc" "$(sed -n 's/^\([0-9]*\) range(s) compared, \([0-9]*\) difference(s)$/\1 \2/p' <<<"$out")"
}

# The line that started this, from a real README: the last release line is missing.
declare_range '^0.54 || ^0.55 || ^0.56' '0.54.0-0.56.99'
check "the range ends before the last release line" "1 1 1" "$(says '| acme/big-thing | >=0.54.0 <0.56 |')"
check "the corrected line passes" "0 1 0" "$(says '| acme/big-thing | >=0.54.0 <0.57 |')"
check "one alternative passes, as in an install command" "0 1 0" "$(says 'composer require acme/big-thing:^0.56')"
check "an alternative that is gone fails" "1 1 1" "$(says 'composer require "acme/big-thing:^0.53"')"
check "an open range from the first version passes" "0 1 0" "$(says 'Needs acme/big-thing 0.54 or later.')"
check "an open range from a later version fails" "1 1 1" "$(says 'Needs acme/big-thing 0.55+.')"
check "an upper end alone passes" "0 1 0" "$(says 'acme/big-thing <0.57')"
check "a wrong upper end alone fails" "1 1 1" "$(says 'acme/big-thing <0.56')"
# shellcheck disable=SC2016  # Markdown, not a command
check "the extension key is the dependency too" "1 1 1" "$(says '`big_thing` (^0.52)')"
check "the form of ext_emconf.php passes" "0 1 0" "$(says 'big_thing: 0.54.0 - 0.56.99')"
check "two ranges on one line are two" "1 2 1" "$(says 'acme/big-thing ^0.56, or acme/big-thing ^0.53')"
check "a longer name is another package" "0 0 0" "$(says 'acme/big-thing-extra ^0.1 and other/acme/big-thing2 ^0.1')"
check "a plain number is no range" "0 0 0" "$(says 'Since acme/big-thing 0.40 this works.')"
check "PHP and TYPO3 are not compared" "0 0 0" "$(says 'PHP ^7.4, TYPO3 >=12, typo3/cms-core ^12.4')"
check "the comment on the line above leaves a line out" "0 0 0" \
  "$(says $'<!-- dependency-range: ignore -->\nacme/big-thing ^0.40')"

check "the comment in one table row leaves the next row in" "1 1 1" \
  "$(says $'| acme/big-thing | ^0.40 <!-- dependency-range: ignore --> |\n| acme/big-thing | ^0.53 |')"
check "a list with commas and a word names alternatives" "0 1 0" "$(says 'Works with acme/big-thing ^0.54, ^0.55 and ^0.56.')"
check "an old one in such a list is found" "1 1 1" "$(says 'acme/big-thing ^0.56 or ^0.53')"
# shellcheck disable=SC2016 # the backticks are Markdown
check "both alternatives of a list in a table are read" "1 1 1" "$(says '| acme/big-thing | `^0.56 \|\| ^0.53` |')"
declare_range '^0.55 || ^0.56 || ^0.57'
check "a list that lacks the newest alternative fails" "1 1 1" "$(says 'acme/big-thing ^0.55 || ^0.56')"
check "one whole alternative passes" "0 1 0" "$(says 'acme/big-thing ^0.56')"
declare_range '^1.0, ^1.5'
check "a comma in composer.json means and" "1 1 1" "$(says 'acme/big-thing ^1.0')"
check "the same range with its comma passes" "0 1 0" "$(says 'acme/big-thing ^1.5')"
declare_range '>=1.0 <1.2.99'
check "an upper bound of composer.json is not rounded" "1 1 1" "$(says 'acme/big-thing >=1.0 <1.3')"
check "the same upper bound passes" "0 1 0" "$(says 'acme/big-thing >=1.0 <1.2.99')"
declare_range '=1.2'
check "one exact version is no range" "1 1 1" "$(says 'acme/big-thing >=1.2.0 <1.3')"
check "the exact version passes" "0 1 0" "$(says 'acme/big-thing =1.2.0')"
declare_range '^0.56@beta || dev-main'
check "a branch and a stability flag do not switch the comparison off" "1 1 1" "$(says 'acme/big-thing ^0.53')"

declare_range '^5.3'
check "a major line in words of the text passes" "0 1 0" "$(says 'acme/big-thing v5.x')"
check "another major line fails" "1 1 1" "$(says 'acme/big-thing 4.x')"
declare_range '^1.2' '1.2.0-1.99.99'
check "1.99.99 ends where ^1.2 ends" "0 1 0" "$(says 'acme/big-thing 1.2.0 - 1.99.99')"
check "the range of conflicts is not read as depends" "1 1 1" "$(says 'big_thing 1.0.0 - 1.2.0')"
declare_range 'dev-main'
check "a branch cannot be compared" "0  " "$(says 'acme/big-thing ^1.0' | sed 's/ 0 0$/  /')"

declare_range '^1.2'
echo 'Text.' >README.md
echo 'acme/big-thing ^1.1' >Documentation/Changelog/1-1.rst
echo 'acme/big-thing ^1.1' >Documentation/Adr/Adr001.rst
echo 'acme/big-thing ^1.1' >Documentation/Upgrade.rst
check "changelog, upgrade page and decision records are history" "0 range(s) compared, 0 difference(s)" "$(python3 "$SCRIPT" 2>&1)"
echo 'acme/big-thing ^1.1' >Documentation/Index.rst
check "the manual is read, with file, line and both ranges" \
  "Documentation/Index.rst:1: acme/big-thing ^1.1, composer.json says ^1.2" "$(python3 "$SCRIPT" | head -1)"

# The item of validate-pre-release.sh. Other items fail here, so only its lines count.
mkdir bin && printf '#!/usr/bin/env bash\nexit 1\n' >bin/gh && chmod +x bin/gh
git init -q -b main . && git -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init
item() { PATH="$work/bin:$PATH" bash "$HERE/../validate-pre-release.sh" 2>&1 | grep -A1 'Version ranges'; }
check "the item fails and lists the place" \
  "  FAIL  Version ranges in README.md and Documentation/ (1 range(s) compared, 1 difference(s): correct the text, or mark an old range that is meant with the comment \"dependency-range: ignore\")
          Documentation/Index.rst:1: acme/big-thing ^1.1, composer.json says ^1.2" "$(item)"
rm Documentation/Index.rst
check "nothing compared is no pass" "" "$(item)"
echo 'acme/big-thing ^1.2' >README.md
check "the item passes" "  PASS  Version ranges in README.md and Documentation/ (1 range(s) compared, 0 difference(s))" "$(item)"
printf 'acme/big-thing ^1.1\n\nacme/big-thing ^1.0\n' >README.md
check "each difference is indented like the lines of the other items" 2 "$(PATH="$work/bin:$PATH" bash "$HERE/../validate-pre-release.sh" 2>&1 | grep -c '^          README.md:')"
echo '[]' >composer.json
check "a broken composer.json is no pass" yes "$(grep -q 'WARN .*not compared: composer.json cannot be read' <<<"$(item)" && echo yes)"
rm composer.json
check "a repository without composer.json has no such item" "" "$(item)"

printf '%s cases\n' "$ran"
exit "$fail"

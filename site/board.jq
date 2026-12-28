# SPDX-License-Identifier: MPL-2.0
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# Writes requests.html's board for site/build.sh: { "speed": html, "lists": html }.
#   jq -n --slurpfile own site/board.json --slurpfile service ANSWER --argjson now SECONDS -f site/board.jq
# own is site/board.json; service is the service's /board.json answer, or nothing when it did not answer. The service's
# words come from strangers' emails, so every text goes through @html and an item or vote in any other shape is dropped.

def plural($n; $word): "\($n) \($word)" + (if $n == 1 then "" else "s" end);
# Seconds as the page says them: minutes under an hour, hours under a day, then days and hours.
def span:
  ([. / 60 | round, 1] | max) as $m
  | if $m < 60 then plural($m; "minute")
    else ($m / 60 | round) as $h
    | if $h < 24 then plural($h; "hour")
      else plural($h / 24 | floor; "day") + (if $h % 24 > 0 then " " + plural($h % 24; "hour") else "" end) end end;
# A time in site/board.json, or a day from the service, which counts from that day's start in UTC.
def seconds: if test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$") then . + "T00:00:00Z" | fromdateiso8601 else fromdateiso8601 end;
def text: type == "string" and length > 0;
def time: text and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}(T[0-9]{2}:[0-9]{2}:[0-9]{2}Z)?$");
def id: text and test("^[a-z0-9-]{1,64}$");
def kinds: { bug: "Bug", feature: "Feature" };

($service[0] // null) as $answer
| ($answer | type == "object" and (.items | type == "array") and (.votes | type == "object")) as $votes
| (if $votes then [$answer.items[] | select((.id | id) and kinds[.kind] and (.title | text) and ((.line // "") | type == "string") and (.day | time))]
   else [] end) as $theirs
| ($theirs | map({ key: .id, value: . }) | from_entries) as $sent
| [$own[0].items[] | select((.id | id) and kinds[.kind] and (.title | text) and (.found | time) and ((.done // "2000-01-01") | time)
      and ((.version // "0") | type == "string" and test("^[0-9][0-9A-Za-z.+-]*$")))
    | { id, kind, title, line: $sent[.id].line, found: (.found | seconds), done: (.done // null | if . then seconds else null end), version,
        confirmed: (.confirmed == true), email: (.email == true) }] as $ours
# An emailed item that site/board.json names by its id takes what that line says of it: done, its version, confirmed.
| ($ours | map({ key: .id, value: true }) | from_entries) as $mine
| [$theirs[] | select($mine[.id] | not) | { id, kind, title, line, found: (.day | seconds), done: null, version: null, confirmed: false, email: true }] as $emailed
| [$ours[], $emailed[] | .score = (if $votes then ($answer.votes[.id] // 0 | if type == "number" then floor else 0 end) else null end)] as $all
| [$all[] | select(.done == null)] | sort_by(-(.score // 0), .found) as $open
| [$all[] | select(.done != null)] | sort_by(-.done) as $done
| [$done[] | select(.kind == "bug") | .done - .found] | sort as $fixes
| ($fixes | length) as $n
| def item($done):
    "<li class=\"it\(if $done then " done" else "" end)\" id=\"\(.id)\">"
    + (if $done then "<svg class=\"ck\" viewBox=\"0 0 20 20\" aria-hidden=\"true\"><path d=\"m5 10.5 3.3 3.3L15 7\"/></svg>"
       elif .score != null then "<div class=\"vote\" data-item=\"\(.id)\" role=\"group\" aria-label=\"\(.title | @html)\">"
         + "<button type=\"button\" data-vote=\"1\" aria-label=\"Vote up\" aria-pressed=\"false\" hidden><svg viewBox=\"0 0 16 16\" aria-hidden=\"true\"><path d=\"m3.5 10 4.5-4.5L12.5 10\"/></svg></button>"
         + "<b title=\"Votes\">\(.score)</b>"
         + "<button type=\"button\" data-vote=\"-1\" aria-label=\"Vote down\" aria-pressed=\"false\" hidden><svg viewBox=\"0 0 16 16\" aria-hidden=\"true\"><path d=\"m3.5 6 4.5 4.5L12.5 6\"/></svg></button></div>"
       else "" end)
    + "<div class=\"tx\"><h3>\(.title | @html)</h3>"
    + (if .line and .line != "" then "<p>\(.line | @html)</p>" else "" end)
    + "<p class=\"about\"><span class=\"tag\">\(kinds[.kind])</span>"
    + (if $done then "<span>\(if .kind == "bug" then "Fixed" else "Built" end) in \(.done - .found | span)</span>"
         + "<span class=\"q\">\(if .version then "Out in Loon \(.version | @html)" else "Comes with the next Loon" end)</span>"
       else "<span>Open \($now - .found | span)</span>" end)
    + (if .email then "<span class=\"q\">From an email\(if .kind == "bug" and ($done or .confirmed | not) then ", not confirmed yet" else "" end)</span>" else "" end)
    + "</p></div></li>";
{
  speed: (if $n == 0 then "" else
    ((if $n % 2 == 1 then $fixes[($n - 1) / 2] else ($fixes[$n / 2 - 1] + $fixes[$n / 2]) / 2 end) | span) as $middle
    | "    <div class=\"speed\"><b>\($middle)</b><p>Half of our \($n) bug \(if $n == 1 then "fix" else "fixes" end) took less than this. The longest took \($fixes[-1] | span).</p></div>" end),
  lists: ("  <nav class=\"tabs\" aria-label=\"Lists\"><a href=\"#open\">Open <span>\($open | length)</span></a><a href=\"#done\">Done <span>\($done | length)</span></a></nav>\n"
    + "  <div class=\"list\" id=\"open\"><h2>Open</h2>"
    + (if $votes and ([$all[] | select(.email)] | length) == 0 then "<p class=\"note\">Nobody has written in yet. We found these ourselves.</p>" else "" end)
    + "<p class=\"note\" role=\"status\" data-said></p>"
    + "<ul>\([$open[] | item(false)] | join(""))</ul></div>\n"
    + "  <div class=\"list\" id=\"done\"><h2>Done</h2><ul>\([$done[] | item(true)] | join(""))</ul></div>")
}

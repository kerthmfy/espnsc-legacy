ESPN Revival fixtures
======================

Drop a file here to make the probe answer a route instead of passing it through.

Name it after the request path, with everything that is not a-z or 0-9 replaced
by a single dash, and the dots kept as dashes:

  http://api.espn.com/v1/sports/basketball/nba/events
  -> v1-sports-basketball-nba-events.json

  http://api.espn.com/v1/sports/football/nfl/news?limit=10
  -> v1-sports-football-nfl-news.json      (the query string is dropped)

The host is part of the name too, at the front:

  api-espn-com-v1-sports-basketball-nba-events.json

Check the probe log (Documents/espn-probe.jsonl) for the exact URL the app
asked for, then work from that. A fixture hit is logged with "fixture":true.

Fixtures are served with Content-Type: application/json and status 200. Nothing
else is set, so if the app turns out to want XML or a plist, the tweak needs a
small change -- the log will say so by what the app does with the response.

Files here are ESPN's public data, not app content.

def nes: type == "string" and length > 0;
def arr: type == "array";
def ts_ok: nes and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$");
def why_ok: (has("why") | not) or (.why | nes);
def by_event:
  if .event == "writer_done" then (.agent | nes) and (.task | nes) and (.gaps | arr) and (.deviations | arr)
  elif .event == "fix_sent" then (.agent | nes) and (.task | nes) and (.rule | nes) and (.source | nes) and (.file | nes)
  elif .event == "gate" then (.gate | . == "spec" or . == "slice1" or . == "rule-map") and (.item | nes) and (.decision | . == "accept" or . == "reject" or . == "change")
  elif .event == "commit" then (.oid | nes and test("^[0-9a-f]{40}$"))
  else false end;
type == "object" and (.ts | ts_ok) and (.branch | nes) and (.event | nes) and why_ok and by_event

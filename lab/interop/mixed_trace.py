"""Static labels in a disposable copy. Never print peer data, IDs or keys."""
import shutil
import sys
from pathlib import Path
out = Path(sys.argv[1]).resolve()
assert not out.is_relative_to(Path.cwd()) and not any(out.iterdir())
for name in ("Cargo.toml", "Cargo.lock"):
    shutil.copy(name, out)
shutil.copytree("crates", out/"crates")
def mark(file, before, extra):
    p = out/"crates/api/src"/file
    s = p.read_text()
    assert before in s
    p.write_text(s.replace(before,extra+"\n"+before))
mark("direct.rs","t.receive(&packet).map_err(store)?;",'eprintln!("lab: outer message");')
mark("contact.rs","let sealed = bytes",'eprintln!("lab: correct frame size");')
mark("contact.rs","let incoming =","""eprintln!("lab: session authenticated");""")
mark("contact.rs","if incoming.order !=",'''eprintln!("lab: decoded in order {}", incoming.order == agent::Order::Next);''')
mark("agent.rs","let content = match take",'''eprintln!("lab: text {} receipt {} hello {} order {}", input.first()==Some(&b'M'), input.first()==Some(&b'V'),input.first()==Some(&b'H'),order==Order::Next);''')
mark("chat.rs","let env: Envelope<Box<RawValue>>",'''if let Ok(v)=serde_json::from_slice::<serde_json::Value>(bytes){
eprintln!("lab: array {} new {} probe {} info {} id {} version {} size {}",v.is_array(), v["event"]=="x.msg.new",v["event"]=="x.info.probe", v["event"]=="x.info", v["msgId"].is_string(), v["v"].is_string(),v.as_object().map_or(0, |x|x.len()));
} else {eprintln!("lab: binary");}''')
mark("chat.rs","version(env.v.as_deref()",'''eprintln!("lab: chat event");''')
mark("chat.rs","let content: Content =",'''eprintln!("lab: chat params");''')
mark("chat.rs","validate(&content.text)?;",'''eprintln!("lab: text accepted");''')


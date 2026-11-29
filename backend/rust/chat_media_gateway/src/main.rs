//! Staged loopback-only SFU. Its only control channel is an inherited private pipe.
//! No public grant parser, network control listener, recording or media storage.
use std::{collections::BTreeMap, io::{self, BufRead, Read, Write, ErrorKind}, net::{SocketAddr,UdpSocket,Ipv4Addr,IpAddr}, sync::{Arc,mpsc}, thread, time::{Duration,Instant}};
use str0m::{Candidate,Event,Input,Output,Rtc};
use str0m::change::{SdpAnswer,SdpPendingOffer,SdpOffer};
use str0m::format::Codec;
use str0m::media::{Direction,MediaKind,MediaTime,Mid};
use str0m::net::{Protocol,Receive};
const MAX_FRAME: usize=256*1024;
const MAX_PEERS:usize=100;
const MAX_ROOM:usize=100;
const MAX_SELECTED_VIDEO:usize=4;
const MAX_LINE:usize=1100000;
const MAX_TTL:u64=8000;
const AUDIO:&[u8]=&[0xf8,0xff,0xfe];
const VIDEO:&[u8]=&[0xd0,0x2,0x0,0x9d,0x1,0x2a,0x20,0x0,0x20,0x0,0x0,0x47,0x8,0x85,0x85,0x88,0x85,0x84,0x88,0x2,0x2,0x2,0x75,0xaa,0x3,0xf8,0x2,0x8,0x21,0x29,0x9e,0x70,0xfe,0xfb,0x68,0x97,0xff,0x3d,0x33,0x5e,0x60,0xff,0x27,0x3f,0xfd,0xb9,0x1f,0xed,0xc8,0xff,0x6e,0x47,0xff,0xb6,0xc2,0x0];
type Res<T>=Result<T,()>;
fn hex(b:&[u8])->String { b.iter().map(|x|format!("{x:02x}")).collect() }
fn unhex(s:&str)->Res<String>{if s.len()>1048576||s.len()%2!=0||!s.is_ascii(){return Err(())} let b=(0..s.len()).step_by(2).map(|i|u8::from_str_radix(&s[i..i+2],16).map_err(|_|())).collect::<Res<Vec<_>>>()?;String::from_utf8(b).map_err(|_|())}
fn number<T:std::str::FromStr>(s:&str)->Res<T>{s.parse().map_err(|_|())}
fn key(s:&str)->bool { !s.is_empty() && s.len()<=96 && s.bytes().all(|c|c.is_ascii_alphanumeric()||c==b'-'||c==b'_') }
fn flag(s:&str)->Res<bool>{match s{"0"=>Ok(false),"1"=>Ok(true),_=>Err(())}}
fn expiry(s:&str)->Res<Instant>{let ms:u64=number(s)?;if ms==0||ms>MAX_TTL{return Err(())} Ok(Instant::now()+Duration::from_millis(ms))}
#[derive(Clone)]
struct NetScope { bind: Ipv4Addr, peers: Vec<Ipv4Addr>, lan: bool }
fn private_v4(s:&str)->Res<Ipv4Addr>{let a:Ipv4Addr=number(s)?;let o=a.octets();if !a.is_private()||o[3]==0||o[3]==255{return Err(())}Ok(a)}
impl NetScope {
 fn loopback()->Self{Self{bind:Ipv4Addr::LOCALHOST,peers:vec![],lan:false}}
 fn lan(bind:&str,peers:&str)->Res<Self>{let bind=private_v4(bind)?;let mut p=Vec::new();for v in peers.split(','){let a=private_v4(v)?;if p.contains(&a)||p.len()>=8{return Err(())}p.push(a);}if p.is_empty(){return Err(())}Ok(Self{bind,peers:p,lan:true})}
 fn permits(&self,addr:IpAddr)->bool{if self.lan{match addr{IpAddr::V4(a)=>self.peers.contains(&a),_=>false}}else{addr.is_loopback()}}
}
struct Frame{mid:Mid,codec:Codec,wall:Instant,time:MediaTime,data:Arc<[u8]>}
struct Link{scope:NetScope,rtc:Rtc,sock:UdpSocket,addr:SocketAddr,deadline:Instant,frames:Vec<Frame>,connected:bool,rx:u64,tx:u64,retirement_observer:bool,retired_udp_resets:u64}
impl Link{
 fn new(scope:&NetScope)->Res<Self>{let sock=UdpSocket::bind(SocketAddr::from((scope.bind,0))).map_err(|_|())?;sock.set_nonblocking(true).map_err(|_|())?;let addr=sock.local_addr().map_err(|_|())?;let now=Instant::now();let mut rtc=Rtc::builder().set_crypto_provider(Arc::new(str0m::crypto::from_feature_flags())).build(now);rtc.add_local_candidate(Candidate::host(addr,"udp").map_err(|_|())?);let mut l=Self{scope:scope.clone(),rtc,sock,addr,deadline:now,frames:Vec::new(),connected:false,rx:0,tx:0,retirement_observer:false,retired_udp_resets:0};l.drain()?;Ok(l)}
 // Only the explicit synthetic-client observer command can arm this path.
 // WSAECONNRESET on UDP means an earlier datagram hit a closed remote port.
 fn observe_udp_reset(&mut self,e:&io::Error)->bool{
  if self.retirement_observer && cfg!(windows) && e.raw_os_error()==Some(10054){self.retired_udp_resets+=1;true}else{false}
 }
 fn ready(&self)->bool{self.connected&&self.rtc.is_connected()}
 fn drain(&mut self)->Res<()>{for _ in 0..512{match self.rtc.poll_output().map_err(|_|())?{
  Output::Timeout(t)=>{self.deadline=t;return Ok(())},Output::Transmit(t)=>{if self.scope.permits(t.destination.ip()){match self.sock.send_to(&t.contents,t.destination){Ok(_)=>self.tx+=1,Err(e) if e.kind()==ErrorKind::WouldBlock=>{},Err(e) if self.observe_udp_reset(&e)=>{},Err(e)=>{if self.retirement_observer{eprintln!("retired observer send error: {e:?}");}return Err(())}}}},Output::Event(Event::Connected)=>self.connected=true,
  Output::Event(Event::MediaData(d))=>{if self.frames.len()<32&&d.data.len()<=MAX_FRAME {let codec=d.params.spec().codec;if matches!(codec,Codec::Opus|Codec::Vp8){self.frames.push(Frame{mid:d.mid,codec,wall:d.network_time,time:d.time,data:d.data});}}},Output::Event(_)=>{}
 }}Err(())}
 fn step(&mut self)->Res<()>{let mut buf=[0u8;65536];for _ in 0..32{match self.sock.recv_from(&mut buf){Ok((n,source))=>{if !self.scope.permits(source.ip()){continue}let Ok(contents)=buf[..n].try_into() else {continue};self.rx+=1;if self.rtc.handle_input(Input::Receive(Instant::now(),Receive{proto:Protocol::Udp,source,destination:self.addr,contents})).is_ok(){self.drain()?;}},Err(e) if e.kind()==ErrorKind::WouldBlock=>break,Err(e) if self.observe_udp_reset(&e)=>break,Err(e)=>{if self.retirement_observer{eprintln!("retired observer receive error: {e:?}");}return Err(())}}}
 let now=Instant::now();if now>=self.deadline{self.rtc.handle_input(Input::Timeout(now)).map_err(|_|())?;self.drain()?;}Ok(())}
 fn write(&mut self,mid:Mid,codec:Codec,wall:Instant,time:MediaTime,data:Arc<[u8]>)->Res<bool>{if !self.ready(){return Ok(false)}let Some(w)=self.rtc.writer(mid) else{return Ok(false)};let Some(pt)=w.payload_params().find(|p|p.spec().codec==codec).map(|p|p.pt()) else{return Ok(false)};w.write(pt,wall,time,data).map_err(|_|())?;self.drain()?;Ok(true)}
}
struct Peer{link:Link,room:String,slot:usize,n:usize,video:bool,audio_only:bool,expires:Instant,pending:Option<SdpPendingOffer>,up:(Mid,Option<Mid>),down:Vec<(usize,Mid,Option<Mid>)>,received:[u64;2],forwarded:[u64;2]}
impl Peer{
 fn open(room:String,slot:usize,n:usize,video:bool,expires:Instant,scope:&NetScope,selected:&[usize])->Res<(Self,String)>{let mut link=Link::new(scope)?;let mut ch=link.rtc.sdp_api();let a=ch.add_media(MediaKind::Audio,Direction::RecvOnly,None,None,None);let v=if video{Some(ch.add_media(MediaKind::Video,Direction::RecvOnly,None,None,None))}else{None};let mut down=Vec::new();for i in 0..n{if i!=slot{let a=ch.add_media(MediaKind::Audio,Direction::SendOnly,None,None,None);let v=if video&&selected.contains(&i){Some(ch.add_media(MediaKind::Video,Direction::SendOnly,None,None,None))}else{None};down.push((i,a,v));}}let (offer,pending)=ch.apply().ok_or(())?;let sdp=hex(offer.to_sdp_string().as_bytes());link.drain()?;Ok((Self{link,room,slot,n,video,audio_only:!video,expires,pending:Some(pending),up:(a,v),down,received:[0;2],forwarded:[0;2]},sdp))}
 fn active(&self)->bool{Instant::now()<self.expires}
 fn answer(&mut self,s:&str)->Res<()>{let ans=SdpAnswer::from_sdp_string(&unhex(s)?).map_err(|_|())?;let pending=self.pending.take().ok_or(())?;self.link.rtc.sdp_api().accept_answer(pending,ans).map_err(|_|())?;self.link.drain()}
}
fn prune(peers:&mut BTreeMap<String,Peer>){peers.retain(|_,p|p.active());}
fn tick(peers:&mut BTreeMap<String,Peer>){prune(peers);let mut frames=Vec::new();peers.retain(|id,p|{if p.link.step().is_err(){return false}frames.extend(std::mem::take(&mut p.link.frames).into_iter().map(|f|(id.clone(),f)));true});for (id,f) in frames{let Some(src)=peers.get_mut(&id) else{continue};if !src.active()||!src.link.ready(){continue}let k=match f.codec{Codec::Opus if src.up.0==f.mid=>0,Codec::Vp8 if src.up.1==Some(f.mid)=>1,_=>continue};src.received[k]+=1;let room=src.room.clone();let slot=src.slot;let mut bad=Vec::new();for (dst,p) in peers.iter_mut(){if dst==&id||p.room!=room||!p.active()||!p.link.ready()||(k==1&&p.audio_only){continue}let Some((_,a,v))=p.down.iter().find(|(i,_,_)|*i==slot) else{continue};let mid=if k==0{Some(*a)}else{*v};if let Some(mid)=mid{match p.link.write(mid,f.codec,f.wall,f.time,f.data.clone()){Ok(true)=>p.forwarded[k]+=1,Ok(false)=>{},Err(_)=>bad.push(dst.clone())}}}for dst in bad{peers.remove(&dst);}}}
fn command(peers:&mut BTreeMap<String,Peer>,s:&str,scope:&NetScope)->Res<String>{prune(peers);let t:Vec<_>=s.split_ascii_whitespace().collect();match t.as_slice(){
 ["OPEN",id,room,slot,n,video,ttl]=>{let n:usize=number(n)?;let slot:usize=number(slot)?;let video=flag(video)?;let expires=expiry(ttl)?;if !key(id)||!key(room)||!(1..=8).contains(&n)||slot>=n||peers.len()>=MAX_PEERS||peers.contains_key(*id)||peers.values().any(|p|p.room==*room&&(p.slot==slot||p.n!=n||p.video!=video)){return Err(())}let (p,sdp)=Peer::open(room.to_string(),slot,n,video,expires,scope,&(0..n).filter(|i|*i!=slot).collect::<Vec<_>>())?;let mut tracks=vec![format!("up:{}:{}",p.up.0,p.up.1.map(|m|m.to_string()).unwrap_or_else(||"-".into()))];for (i,a,v) in &p.down{tracks.push(format!("{i}:{a}:{}",v.map(|m|m.to_string()).unwrap_or_else(||"-".into())));}peers.insert(id.to_string(),p);Ok(format!("{sdp} {}",tracks.join(",")))},
 ["OPEN_SELECTED",id,room,slot,n,video,ttl,selection]=>{let n:usize=number(n)?;let slot:usize=number(slot)?;let video=flag(video)?;let expires=expiry(ttl)?;if !key(id)||!key(room)||!(1..=MAX_ROOM).contains(&n)||slot>=n||peers.len()>=MAX_PEERS||peers.contains_key(*id)||peers.values().any(|p|p.room==*room&&(p.slot==slot||p.n!=n||p.video!=video)){return Err(())}let selected:Vec<usize>=if *selection=="-"{vec![]}else{if selection.len()>16{return Err(())}selection.split(',').map(number::<usize>).collect::<Res<Vec<_>>>()?};if selected.len()>MAX_SELECTED_VIDEO||(!video&&!selected.is_empty())||selected.iter().enumerate().any(|(j,i)|*i>=n||*i==slot||selected[..j].contains(i)){return Err(())}let (p,sdp)=Peer::open(room.to_string(),slot,n,video,expires,scope,&selected)?;if sdp.len()>1048576{return Err(())}let mut tracks=vec![format!("up:{}:{}",p.up.0,p.up.1.map(|m|m.to_string()).unwrap_or_else(||"-".into()))];for (i,a,v) in &p.down{tracks.push(format!("{i}:{a}:{}",v.map(|m|m.to_string()).unwrap_or_else(||"-".into())));}peers.insert(id.to_string(),p);Ok(format!("{sdp} {}",tracks.join(",")))},
 ["ANSWER",id,sdp]=>{let res=peers.get_mut(*id).ok_or(())?.answer(sdp);if res.is_err(){peers.remove(*id);return Err(())}Ok("answered".into())},
 ["RENEW",id,ttl]=>{let exp=expiry(ttl)?;let p=peers.get_mut(*id).ok_or(())?;p.expires=exp;Ok("renewed".into())},
 ["AUDIO_ONLY",id,value]=>{let p=peers.get_mut(*id).ok_or(())?;p.audio_only=flag(value)?||!p.video;Ok("updated".into())},
 ["DROP",id]=>{peers.remove(*id);Ok("dropped".into())},
 ["STATUS",id]=>{let p=peers.get(*id).ok_or(())?;Ok(format!("{} {} {} {} {} {} {}",u8::from(p.link.ready()),p.received[0],p.received[1],p.forwarded[0],p.forwarded[1],p.link.rx,p.link.tx))},
 ["PING"]=>Ok("pong".into()),_=>Err(())}}
fn reply(result:Res<String>){let mut out=io::stdout().lock();match result{Ok(x)=>writeln!(out,"OK {x}").unwrap(),Err(())=>writeln!(out,"ERR").unwrap()};out.flush().unwrap()}
// Reader thread has a bounded channel; EOF terminates all peers, independent of lease TTL.
fn input()->mpsc::Receiver<String>{let (tx,rx)=mpsc::sync_channel(8);thread::spawn(move||{let mut r=io::stdin().lock();loop{let mut s=String::new();match (&mut r).take((MAX_LINE+1) as u64).read_line(&mut s){Ok(n) if n>0&&n<=MAX_LINE&&s.ends_with('\n')=>{if tx.send(s).is_err(){break}},_=>break}}});rx}
fn server(scope:&NetScope){let rx=input();let mut peers=BTreeMap::new();loop{tick(&mut peers);match rx.recv_timeout(Duration::from_millis(1)){Ok(s)=>{if s.trim()=="QUIT"{reply(Ok("bye".into()));break}reply(command(&mut peers,&s,scope))},Err(mpsc::RecvTimeoutError::Timeout)=>{},Err(_)=>break}}}
// Synthetic client mode is a separate process, available only in this staged binary.
// It sends constant test payloads, not camera/microphone captures.
fn client(scope:&NetScope)->Res<()>{let rx=input();let mut l=Link::new(scope)?;let mut counts:BTreeMap<String,[u64;2]>=BTreeMap::new();let mut clock=0;loop{if l.step().is_err(){eprintln!("synthetic client transport step failed; retired observer={} reset_count={}",l.retirement_observer,l.retired_udp_resets);return Err(())}for f in std::mem::take(&mut l.frames){let k=match f.codec{Codec::Opus if f.data.as_ref()==AUDIO=>0,Codec::Vp8 if f.data.as_ref()==VIDEO=>1,_=>return Err(())};counts.entry(f.mid.to_string()).or_insert([0,0])[k]+=1;}
 match rx.recv_timeout(Duration::from_millis(1)){Ok(s)=>{let t:Vec<_>=s.split_ascii_whitespace().collect();let res=match t.as_slice(){["OFFER",sdp]=>{let o=SdpOffer::from_sdp_string(&unhex(sdp)?).map_err(|_|())?;let a=l.rtc.sdp_api().accept_offer(o).map_err(|_|())?;l.drain()?;Ok(hex(a.to_sdp_string().as_bytes()))},["STATUS"]=>Ok(u8::from(l.ready()).to_string()),["OBSERVE_RETIREMENT"]=>{if !l.ready(){Err(())}else{l.retirement_observer=true;Ok("observing".into())}},["OBSERVER_RESETS"]=>{if l.retirement_observer{Ok(l.retired_udp_resets.to_string())}else{Err(())}},["SEND",a,v]=>{clock+=20;let amid:Mid=Mid::from(*a);let aok=l.write(amid,Codec::Opus,Instant::now(),MediaTime::from_millis(clock),Arc::from(AUDIO))?;let vok=if *v!="-"{l.write(Mid::from(*v),Codec::Vp8,Instant::now(),MediaTime::from_millis(clock),Arc::from(VIDEO))?}else{true};if aok&&vok{Ok("sent".into())}else{Err(())}},["COUNTS"]=>Ok(counts.iter().map(|(mid,c)|format!("{mid}:{}:{}",c[0],c[1])).collect::<Vec<_>>().join(",")),["QUIT"]=>{reply(Ok("bye".into()));return Ok(())},_=>Err(())};reply(res)},Err(mpsc::RecvTimeoutError::Timeout)=>{},Err(_)=>return Ok(())}}
}
fn main(){let args:Vec<String>=std::env::args().skip(1).collect();let result=match args.as_slice(){[m] if m=="server"=>{server(&NetScope::loopback());Ok(())},[m] if m=="synthetic-client"=>client(&NetScope::loopback()),[m,b,p] if m=="server-lan"=>NetScope::lan(b,p).map(|scope|server(&scope)),[m,b,p] if m=="synthetic-client-lan"=>NetScope::lan(b,p).and_then(|scope|client(&scope)),_=>Err(())};if result.is_err(){std::process::exit(2)}}

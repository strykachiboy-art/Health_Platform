//! Native painter for the bounded server-generated professional presentation plan.
//! The legacy protocol and L02 correction routines are unchanged. This path
//! allocates distinct source-Unicode CIDs from the outset for both font faces.
use super::{PrintRequest, UnicodeCodes, check_str, palette_rgb, invoice_cells, ordered_tests, MAX_PDF};
use lopdf::{Dictionary, Document, Object, ObjectId, Stream};
use serde::Deserialize;
use std::fmt::Write as _;
use std::path::PathBuf;

const W:f64=595.2756;
const H:f64=841.8898;
const BAD:&str="invalid professional presentation";
const DISCLAIMER:&str="This copy does not prove payment, clinical verification, diagnosis, signature, delivery, or chart release.";
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Plan {family:String,pages:Vec<Page>}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Page {text:Vec<Text>,rects:Vec<Rect>,logo:Option<[f64;4]>}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Text {text:String,x:f64,y:f64,size:u8,bold:bool,color:String,tag:String}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Rect {x:f64,y:f64,w:f64,h:f64,color:String}
fn norm(s:&str)->String {s.chars().filter(|c|!c.is_whitespace()).collect()}
fn name(s:&str)->Object {Object::Name(s.as_bytes().to_vec())}
fn array(v:Vec<Object>)->Object {Object::Array(v)}
fn dict(entries:&[(&str,Object)])->Dictionary {let mut d=Dictionary::new();for (k,v) in entries {d.set(*k,v.clone());}d}
fn real(v:f64)->Object {Object::Real(v)}
fn num(v:i64)->Object {Object::Integer(v)}
fn reference(v:ObjectId)->Object {Object::Reference(v)}
fn rgb(s:&str)->Result<[f64;3],&'static str> {
    if s.len()!=7 || !s.starts_with('#') || !s.as_bytes()[1..].iter().all(|c|matches!(*c,b'0'..=b'9'|b'A'..=b'F')) {return Err(BAD)}
    let mut result=[0.;3];for (i,n) in result.iter_mut().enumerate(){*n=u8::from_str_radix(&s[1+i*2..3+i*2],16).map_err(|_|BAD)? as f64/255.;}Ok(result)
}
fn color_ok(s:&str,p:&str,q:&str)->bool {s==p||s==q||matches!(s,"#142A3A"|"#536575"|"#D6DFE6"|"#F1F5F7"|"#842020"|"#FCF2F1"|"#FFFFFF")}
fn luminance(s:&str)->Result<f64,&'static str>{
    let [r,g,b]=rgb(s)?;
    let f=|x:f64| if x<=0.04045 {x/12.92} else {((x+0.055)/1.055).powf(2.4)};
    Ok(0.2126*f(r)+0.7152*f(g)+0.0722*f(b))
}
fn contrast(a:&str,b:&str)->Result<f64,&'static str>{
    let a=luminance(a)?;let b=luminance(b)?;Ok((a.max(b)+0.05)/(a.min(b)+0.05))
}
pub(super) fn validate_studio(b:&super::Branding)->Result<(),&'static str>{
    if let Some(s)=&b.studio {
        if !matches!(s.output_mode.as_str(),"full"|"ink_saving"|"monochrome")||luminance(&s.background_color)?<0.80{return Err(BAD)}
        for c in [&b.primary_color,&b.secondary_color] {if contrast(c,&s.background_color)?<4.5||contrast(c,"#FFFFFF")?<4.5{return Err(BAD)}}
        for bg in [s.background_color.as_str(),"#FFFFFF","#F1F5F7"] {if contrast(&s.text_color,bg)?<7.0{return Err(BAD)}}
        for bg in [s.background_color.as_str(),"#FFFFFF","#FCF2F1"] {if contrast(&s.warning_color,bg)?<4.5{return Err(BAD)}}
        let [r,g,v]=rgb(&s.warning_color)?;let hi=r.max(g).max(v);let lo=r.min(g).min(v);let d=hi-lo;
        if hi==0.0||d/hi<0.35{return Err(BAD)}
        let h=60.0*(if hi==r {((g-v)/d).rem_euclid(6.0)} else if hi==g {(v-r)/d+2.0} else {(r-g)/d+4.0});
        if h>50.0&&h<330.0{return Err(BAD)}
    }Ok(())
}
fn studio_text_ok(c:&str,b:&super::Branding)->bool{
    color_ok(c,&b.primary_color,&b.secondary_color)||b.studio.as_ref().map_or(false,|s| c==s.text_color||c==s.warning_color)
}
fn studio_paper(b:&super::Branding)->&str{
    b.studio.as_ref().filter(|s|s.output_mode=="full").map_or("#FFFFFF",|s|s.background_color.as_str())
}
fn studio_warning(b:&super::Branding)->&str{b.studio.as_ref().map_or("#842020",|s|s.warning_color.as_str())}
fn monochrome(b:&super::Branding)->bool{b.studio.as_ref().map_or(false,|s|s.output_mode=="monochrome")}
fn render_rgb(c:&str,b:&super::Branding)->Result<[f64;3],&'static str>{
    let [r,g,v]=rgb(c)?;if !monochrome(b){return Ok([r,g,v])}
    let n=((299.0*(r*255.0).round()+587.0*(g*255.0).round()+114.0*(v*255.0).round()+500.0)/1000.0).floor();
    let n=if n<128.0{0.0}else{n/255.0};Ok([n,n,n])
}
fn box_ok(x:f64,y:f64,w:f64,h:f64)->bool {x.is_finite()&&y.is_finite()&&w.is_finite()&&h.is_finite()&&x>=44.8&&y>=21.8&&w>0.&&h>0.&&x+w<=W-44.8&&y+h<=H-17.8}
fn fields_expected(d:&PrintRequest)->Result<String,&'static str>{
    let mut body=String::new();
    let enriched=d.fields.iter().any(|(k,_)|k=="Patient Name");
    let mut pairs=d.fields.iter().filter(|(k,_)|!matches!(k.as_str(),"Invoice Items"|"Outstanding Balance"|"Report Text"|"Ordered Tests")).collect::<Vec<_>>();
    if enriched {pairs.sort_by_key(|(k,_)|if k=="Patient Name" {0} else if k=="Patient Id" {1} else {2});}
    for(k,v) in pairs {body.push_str(k);body.push_str(v);}
    let _=write!(body,"Clinic reference{}Record reference{}Source version{}",d.clinic_id,d.record_id,d.source_version);
    if let Some((_,items))=d.fields.iter().find(|(k,_)|k=="Invoice Items") {
        body.push_str("Invoice Items");let rows=invoice_cells(items)?;
        if rows.is_empty(){body.push_str("No itemized charges recorded");}
        for row in rows {for cell in row {body.push_str(&cell);}}
        let amount=d.fields.iter().find(|(k,_)|k=="Outstanding Balance").ok_or(BAD)?;
        let currency=d.fields.iter().find(|(k,_)|k=="Currency").ok_or(BAD)?;
        body.push_str(if enriched {"Balance Due"} else {"Outstanding Balance"});body.push_str(&currency.1);
        if enriched {
            let (whole,cents)=amount.1.split_once('.').unwrap_or((&amount.1,""));let whole=whole.trim_start_matches('0');let whole=if whole.is_empty(){"0"}else{whole};
            for (i,c) in whole.chars().enumerate(){if i>0&&(whole.len()-i)%3==0{body.push(',');}body.push(c);}
            if !cents.is_empty(){body.push('.');body.push_str(cents);}
        } else {body.push_str(&amount.1);}
    }
    if let Some((_,items))=d.fields.iter().find(|(k,_)|k=="Ordered Tests") {
        body.push_str("Ordered Tests"); for row in ordered_tests(items)? { for cell in row {body.push_str(&cell);} }
    }
    if let Some((_,report))=d.fields.iter().find(|(k,_)|k=="Report Text") {body.push_str("Report Text");body.push_str(report);}
    Ok(norm(&body))
}
fn validate_plan(d:&PrintRequest,plan:&Plan)->Result<(),&'static str>{
    let b=d.branding.as_ref().ok_or(BAD)?;palette_rgb(&b.primary_color)?;palette_rgb(&b.secondary_color)?;
    if b.lines.len()<2||plan.pages.is_empty()||plan.pages.len()>100{return Err(BAD)}
    let org=b.lines[0].strip_prefix("Organisation: ").ok_or(BAD)?;
    let clinic=b.lines[1].strip_prefix("Clinic: ").ok_or(BAD)?;
    let header=norm(&format!("{}{}{}{}{}CONTROLLED DOCUMENT COPY",org,clinic,b.lines[2..].join(" | "),d.title,d.watermark));
    let mut body=String::new();let mut n=0;
    let has_items=match d.fields.iter().find(|(k,_)|k=="Invoice Items") {Some((_,v))=>!invoice_cells(v)?.is_empty(),None=>false};
    let has_tests=d.fields.iter().any(|(k,_)|k=="Ordered Tests");
    let mut table_seen=false;
    for (i,page) in plan.pages.iter().enumerate(){
        if page.text.is_empty()||page.text.len()>1500||page.rects.len()>1000{return Err(BAD)}
        n+=page.text.len();if n>10000{return Err(BAD)}
        match (&b.logo,&page.logo){
            (None,None)=>(),(Some(logo),Some([x,y,w,h]))=>{
                let (max_w,max_h): (f64,f64)=match logo.size.as_deref().unwrap_or("medium") {"small"=>(100.,48.),"medium"=>(120.,64.),"large"=>(144.,80.),_=>return Err(BAD)};
                let scale=(max_w/f64::from(logo.width)).min(max_h/f64::from(logo.height));
                if !box_ok(*x,*y,*w,*h)||(*x-45.).abs()>0.001||(*w-f64::from(logo.width)*scale).abs()>0.001||(*h-f64::from(logo.height)*scale).abs()>0.001 {return Err(BAD)}
                // Verify the exact identity prefix and shared vertical midpoint.
                let identity=norm(&format!("{}{}{}",org,clinic,b.lines[2..].join(" | ")));
                let mut seen=String::new();let mut first:Option<f64>=None;let mut bottom=0.;
                for t in &page.text {
                    if seen==identity {break;}
                    if t.tag!="header" || (t.x-(45.+*w+12.)).abs()>0.001 {return Err(BAD)}
                    seen.push_str(&norm(&t.text));
                    if !identity.starts_with(seen.as_str()) {return Err(BAD)}
                    if first.is_none(){first=Some(t.y-f64::from(t.size));}bottom=t.y;
                }
                let top=first.ok_or(BAD)?;
                if seen!=identity||bottom<=top||(*y+( *h)/2.-(top+bottom)/2.).abs()>0.002||top.min(*y)<57.999|| (top.min(*y)-58.).abs()>0.002 {return Err(BAD)}
            },_=>return Err(BAD),
        }
        let mut head=String::new();let mut foot=String::new();let mut tab=String::new();let mut warning=String::new();let mut disclaimer=String::new();
        let mut phase=0;
        for t in &page.text {
            check_str(&t.text,12000)?;
            if t.text.chars().any(|c|c.is_control())||!(7..=25).contains(&t.size)||!t.x.is_finite()||!t.y.is_finite()||t.x<44.8||t.x>W-44.8||t.y<22.||t.y>H-18.||!studio_text_ok(&t.color,b){return Err(BAD)}
            match t.tag.as_str(){
                "header" if phase==0&&t.color!="#FFFFFF"&&t.y<H-137.=>head.push_str(&t.text),
                "warning" if phase==0&&t.color==studio_warning(b)&&t.y<H-137.=>{head.push_str(&t.text);warning.push_str(&t.text);},
                "body" if phase<=1&&t.color!="#FFFFFF"&&t.y<H-137.=>{phase=1;body.push_str(&t.text);},
                "table_header" if phase<=1&&(has_items||has_tests)&&t.color=="#FFFFFF"&&t.y<H-137.=>{phase=1;tab.push_str(&t.text);},
                "footer" if t.color!="#FFFFFF"&&t.y>=H-132.=>{phase=2;foot.push_str(&t.text);},
                "disclaimer" if t.color==studio_warning(b)&&t.y>=H-132.=>{phase=2;foot.push_str(&t.text);disclaimer.push_str(&t.text);},_=>return Err(BAD),
            }
        }
        if !tab.is_empty(){if norm(&tab)!=(if has_tests {"TestSpecimenPriority"} else {"DescriptionQuantityUnitpriceSubtotal"}) {return Err(BAD)}table_seen=true;}
        let extra=match (&b.verification_url,&b.issued_at) {
            (Some(url),Some(stamp))=>format!("Generated: {} Verification: {} Powered by Stryka-Max",stamp,url.rsplit('/').next().ok_or(BAD)?),
            (None,None)=>String::new(),_=>return Err(BAD),
        };
        let expected_footer=norm(&format!("SOURCE SHA-256: {} BRANDING SHA-256: {} {} {} Page {} of {}",d.source_digest,b.branding_sha256,DISCLAIMER,extra,i+1,plan.pages.len()));
        if norm(&head)!=header||norm(&foot)!=expected_footer||norm(&warning)!=norm(&d.watermark)||norm(&disclaimer)!=norm(DISCLAIMER){return Err(BAD)}
        let mut qr_rects=Vec::new();
        for r in &page.rects {
            if !box_ok(r.x,r.y,r.w,r.h)||!(color_ok(&r.color,&b.primary_color,&b.secondary_color)||r.color==studio_paper(b)){return Err(BAD)}
            if r.y>H-132.+1. {qr_rects.push(r);}
        }
        if let Some(rows)=&b.verification_rows {
            let x=W-45.-84.;let y=H-120.;let step=84./rows.len() as f64;
            let mut expected=vec![(x,y,84.,84.,"#FFFFFF")];
            for (i,row) in rows.iter().enumerate(){let bytes=row.as_bytes();let mut j=0;while j<bytes.len(){if bytes[j]==b'0'{j+=1;continue;}let start=j;while j<bytes.len()&&bytes[j]==b'1'{j+=1;}expected.push((x+start as f64*step,y+i as f64*step,(j-start) as f64*step,step,"#142A3A"));}}
            if qr_rects.len()!=expected.len()||expected.len()<50{return Err(BAD)}
            for (r,(x,y,w,h,c)) in qr_rects.iter().zip(expected){if (r.x-x).abs()>0.001||(r.y-y).abs()>0.001||(r.w-w).abs()>0.001||(r.h-h).abs()>0.001||r.color!=c{return Err(BAD)}}
        }else if !qr_rects.is_empty(){return Err(BAD)}
    }
    if table_seen!=(has_items||has_tests)||norm(&body)!=fields_expected(d)?{return Err(BAD)}
    Ok(())
}
struct Face {raw:Vec<u8>,font:rusttype::Font<'static>,codes:UnicodeCodes,ps:&'static str,bold:bool}
impl Face {
    fn load(path:PathBuf,ps:&'static str,bold:bool)->Result<Self,&'static str>{
        let raw=std::fs::read(path).map_err(|_|BAD)?;if raw.len()>4*1024*1024{return Err(BAD)}
        let font=rusttype::Font::try_from_vec(raw.clone()).ok_or(BAD)?;
        Ok(Self{raw,font,codes:UnicodeCodes::default(),ps,bold})
    }
    fn advance(&self,ch:char)->Result<f64,&'static str>{
        let g=self.font.glyph(ch);if g.id().0==0{return Err(BAD)}
        let m=self.font.v_metrics_unscaled();let s=(m.ascent-m.descent)*1000./f32::from(self.font.units_per_em());
        let width=g.scaled(rusttype::Scale::uniform(s)).h_metrics().advance_width as f64;
        if !width.is_finite()||width<0.||width>4000.{return Err(BAD)}Ok(width)
    }
    fn encode(&mut self,t:&Text)->Result<String,&'static str>{
        let mut result=String::new();let mut width=0.;
        for c in t.text.chars(){let gid=self.font.glyph(c).id().0;let cid=self.codes.assign(c,gid)?;let _=write!(result,"{:04X}",cid);width+=self.advance(c)?*f64::from(t.size)/1000.;}
        if t.x+width>W-44.7{return Err(BAD)}Ok(result)
    }
    fn embed(self,pdf:&mut Document)->Result<ObjectId,&'static str>{
        let m=self.font.v_metrics_unscaled();let em=f64::from(self.font.units_per_em());
        let ascent=f64::from(m.ascent)*1000./em;let descent=f64::from(m.descent)*1000./em;
        // Actual TrueType metrics and source-CID mapping. No synthesized bold.
        let bbox=font_bbox(&self.raw,em)?;
        let mut widths=Vec::new();let mut gidmap=vec![0,0];
        for &(ch,gid) in &self.codes.entries {widths.push(real(self.advance(ch)?));gidmap.extend_from_slice(&gid.to_be_bytes());}
        let cmap=pdf.add_object(Stream::new(Dictionary::new(),self.codes.cmap()));
        let gid=pdf.add_object(Stream::new(Dictionary::new(),gidmap));
        let file=pdf.add_object(Stream::new(dict(&[("Length1",num(self.raw.len() as i64))]),self.raw));
        let fd=pdf.add_object(Object::Dictionary(dict(&[("Type",name("FontDescriptor")),("FontName",name(self.ps)),("Flags",num(32)),("FontBBox",array(bbox.into_iter().map(real).collect())),("ItalicAngle",num(0)),("Ascent",real(ascent)),("Descent",real(descent)),("CapHeight",real(ascent)),("StemV",num(if self.bold{120}else{80})),("FontFile2",reference(file))])));
        let sys=dict(&[("Registry",Object::string_literal("Adobe")),("Ordering",Object::string_literal("Identity")),("Supplement",num(0))]);
        let cid=pdf.add_object(Object::Dictionary(dict(&[("Type",name("Font")),("Subtype",name("CIDFontType2")),("BaseFont",name(self.ps)),("CIDSystemInfo",Object::Dictionary(sys)),("FontDescriptor",reference(fd)),("DW",num(1000)),("W",array(vec![num(1),array(widths)])),("CIDToGIDMap",reference(gid))])));
        Ok(pdf.add_object(Object::Dictionary(dict(&[("Type",name("Font")),("Subtype",name("Type0")),("BaseFont",name(self.ps)),("Encoding",name("Identity-H")),("DescendantFonts",array(vec![reference(cid)])),("ToUnicode",reference(cmap))]))))
    }
}
fn font_bbox(raw:&[u8],em:f64)->Result<[f64;4],&'static str>{
    let u16at=|i:usize|->Result<u16,&'static str>{let b=raw.get(i..i+2).ok_or(BAD)?;Ok(u16::from_be_bytes([b[0],b[1]]))};
    let u32at=|i:usize|->Result<u32,&'static str>{let b=raw.get(i..i+4).ok_or(BAD)?;Ok(u32::from_be_bytes([b[0],b[1],b[2],b[3]]))};
    if !raw.starts_with(&[0,1,0,0])||em<=0.{return Err(BAD)}
    let mut head=None;let mut fs=None;
    for i in 0..usize::from(u16at(4)?){let p=12+16*i;let tag=raw.get(p..p+4).ok_or(BAD)?;let off=u32at(p+8)? as usize;if tag==b"head"{head=Some(off);}if tag==b"OS/2"{fs=Some(u16at(off+8)?);}}
    // Do not embed restricted-license or bitmap-only font programs.
    if fs.ok_or(BAD)?&0x0202!=0{return Err(BAD)}
    let p=head.ok_or(BAD)?+36;
    let mut result=[0.;4];for (i,v) in result.iter_mut().enumerate(){*v=f64::from(u16at(p+2*i)? as i16)*1000./em;}Ok(result)
}
fn faces(family:&str)->Result<[Face;2],&'static str>{
    let (root,files,names)=if cfg!(windows){
        let root=PathBuf::from(std::env::var_os("WINDIR").unwrap_or_else(||"C:\\Windows".into())).join("Fonts");
        match family {"DejaVu"=>(root,["DejaVuSans.ttf","DejaVuSans-Bold.ttf"],["DejaVuSans","DejaVuSans-Bold"]),"Arial"=>(root,["arial.ttf","arialbd.ttf"],["ArialMT","Arial-BoldMT"]),"Segoe"=>(root,["segoeui.ttf","segoeuib.ttf"],["SegoeUI","SegoeUI-Bold"]),_=>return Err(BAD)}
    }else{
        if family!="DejaVu"{return Err(BAD)}
        (PathBuf::from("/usr/share/fonts/truetype/dejavu"),["DejaVuSans.ttf","DejaVuSans-Bold.ttf"],["DejaVuSans","DejaVuSans-Bold"])
    };
    Ok([Face::load(root.join(files[0]),names[0],false)?,Face::load(root.join(files[1]),names[1],true)?])
}
pub(super) fn render(d:&PrintRequest,plan:&Plan)->Result<Vec<u8>,&'static str>{
    validate_plan(d,plan)?;let mut faces=faces(&plan.family)?;
    let b=d.branding.as_ref().ok_or(BAD)?;let mut pdf=Document::with_version("1.4");
    let image_id=if let Some(logo)=&b.logo {
        let mut raw=(0..logo.rgb_hex.len()).step_by(2).map(|i|u8::from_str_radix(&logo.rgb_hex[i..i+2],16).map_err(|_|BAD)).collect::<Result<Vec<_>,_>>()?;
        if monochrome(b){for px in raw.chunks_exact_mut(3){let n=((299*u32::from(px[0])+587*u32::from(px[1])+114*u32::from(px[2])+500)/1000) as u8;px.fill(n);}}
        let mut image=dict(&[("Type",name("XObject")),("Subtype",name("Image")),("Width",num(i64::from(logo.width))),("Height",num(i64::from(logo.height))),("ColorSpace",name("DeviceRGB")),("BitsPerComponent",num(8))]);
        if let Some(alpha)=&logo.alpha_hex {
            let mask=(0..alpha.len()).step_by(2).map(|i|u8::from_str_radix(&alpha[i..i+2],16).map_err(|_|BAD)).collect::<Result<Vec<_>,_>>()?;
            let id=pdf.add_object(Stream::new(dict(&[("Type",name("XObject")),("Subtype",name("Image")),("Width",num(i64::from(logo.width))),("Height",num(i64::from(logo.height))),("ColorSpace",name("DeviceGray")),("BitsPerComponent",num(8))]),mask));
            image.set("SMask",reference(id));
        }
        Some(pdf.add_object(Stream::new(image,raw)))
    }else{None};
    let pages_id=pdf.new_object_id();let mut kids=Vec::new();let mut streams=Vec::new();
    for p in &plan.pages{
        let mut content=String::new();
        if studio_paper(b)!="#FFFFFF"{let [red,g,bl]=rgb(studio_paper(b))?;let _=writeln!(content,"q {:.6} {:.6} {:.6} rg 0 0 {:.4} {:.4} re f Q",red,g,bl,W,H);}
        for r in &p.rects{let [red,g,bl]=render_rgb(&r.color,b)?;let _=writeln!(content,"q {:.6} {:.6} {:.6} rg {:.4} {:.4} {:.4} {:.4} re f Q",red,g,bl,r.x,H-r.y-r.h,r.w,r.h);}
        if let Some([x,y,w,h])=p.logo{let _=writeln!(content,"q {:.4} 0 0 {:.4} {:.4} {:.4} cm /Logo Do Q",w,h,x,H-y-h);}
        for t in &p.text{let [red,g,bl]=render_rgb(&t.color,b)?;let i=if t.bold{1}else{0};let hex=faces[i].encode(t)?;let _=writeln!(content,"q {:.6} {:.6} {:.6} rg BT /F{} {} Tf 1 0 0 1 {:.4} {:.4} Tm <{}> Tj ET Q",red,g,bl,i,t.size,t.x,H-t.y,hex);}
        streams.push(pdf.add_object(Stream::new(Dictionary::new(),content.into_bytes())));
    }
    let [regular,bold]=faces;let regular=regular.embed(&mut pdf)?;let bold=bold.embed(&mut pdf)?;
    let mut resources=dict(&[("Font",Object::Dictionary(dict(&[("F0",reference(regular)),("F1",reference(bold))]))) ]);
    if let Some(id)=image_id{resources.set("XObject",Object::Dictionary(dict(&[("Logo",reference(id))])));}
    let rid=pdf.add_object(Object::Dictionary(resources));
    for sid in streams {let id=pdf.add_object(Object::Dictionary(dict(&[("Type",name("Page")),("Parent",reference(pages_id)),("MediaBox",array(vec![num(0),num(0),real(W),real(H)])),("Resources",reference(rid)),("Contents",reference(sid))])));kids.push(reference(id));}
    pdf.objects.insert(pages_id,Object::Dictionary(dict(&[("Type",name("Pages")),("Count",num(kids.len() as i64)),("Kids",array(kids))])));
    let root=pdf.add_object(Object::Dictionary(dict(&[("Type",name("Catalog")),("Pages",reference(pages_id))])));pdf.trailer.set("Root",reference(root));
    pdf.compress();let mut result=Vec::new();pdf.save_to(&mut result).map_err(|_|BAD)?;
    if result.len()>MAX_PDF||!result.starts_with(b"%PDF-"){return Err(BAD)}Ok(result)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn professional_geometry_has_bounded_a4_frame() {
        assert!(box_ok(45.,45.,505.,4.));
        assert!(!box_ok(0.,45.,505.,4.));
        assert!(!box_ok(45.,45.,600.,4.));
        assert!(!box_ok(45.,f64::NAN,10.,10.));
    }
    #[test]
    fn professional_graphics_palette_is_literal_and_bounded() {
        assert!(rgb("#176B65").is_ok());
        assert!(rgb("#ffffff").is_err());
        assert!(rgb("url(x)").is_err());
        assert!(color_ok("#842020","#176B65","#283548"));
        assert!(!color_ok("#ABABAB","#176B65","#283548"));
    }
}

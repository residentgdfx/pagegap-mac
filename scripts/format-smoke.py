#!/usr/bin/env python3
"""Build disposable original ebook fixtures; run the real Swift import entry point."""
import pathlib, shutil, struct, subprocess, sys, tempfile, zipfile, warnings

ROOT = pathlib.Path(__file__).resolve().parent
# Accept explicit paths (for CI) or run from a checkout / standalone staging area.
SOURCE = pathlib.Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else next(
    p for p in [ROOT / "ReaderFormats.swift", ROOT.parent / "Sources/PageGap/ReaderFormats.swift"] if p.exists())
RUNNER = r"""
import Foundation
@main struct FormatSmoke {
  static func main() throws {
    let dir = URL(fileURLWithPath: CommandLine.arguments[1])
    let data = try Data(contentsOf: dir.appendingPathComponent("cases.json"))
    let tests = try JSONDecoder().decode([String:String].self, from: data)
    for (name, expected) in tests.sorted(by: { $0.key < $1.key }) {
      do {
        let got = try ReaderFormats.read(dir.appendingPathComponent(name))
        guard expected != "<error>", got == expected else {
          fatalError("\(name): expected \(expected.debugDescription); got \(got.debugDescription)")
        }
      } catch {
        guard expected == "<error>" else { fatalError("\(name): \(error)") }
      }
      print("PASS \(name)")
    }
    print("\(tests.count) ebook format cases passed")
  }
}
"""
def epub(output, change=None):
    files = {
       "mimetype": "application/epub+zip",
       "META-INF/container.xml": '<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="Package/book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>',
       "Package/book.opf": '<package xmlns="http://www.idpf.org/2007/opf"><manifest><item id="a" href="../Text/page%20a.xhtml" media-type="application/xhtml+xml"/><item id="b" href="b.xhtml" media-type="application/xhtml+xml"/><item id="skip" href="skip.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="b"/><itemref idref="skip" linear="no"/><itemref idref="a"/></spine></package>',
       "Text/page a.xhtml": '<html><head><title>ignore this</title><style>no</style></head><body><h1>一</h1><p>晨<span>光</span>&amp;海</p></body></html>',
       "Package/b.xhtml": '<html><body><script>if (a < b) bad()</script><p>河&#x7554;</p><p>雨&nbsp;声</p></body></html>',
       "Package/skip.xhtml": '<html><body>skip me</body></html>'
    }
    if change: change(files)
    with zipfile.ZipFile(output, "w") as z:
        for name, text in files.items():
            z.writestr(name, text, compress_type=zipfile.ZIP_STORED if name=="mimetype" else zipfile.ZIP_DEFLATED)

def mobi(path, records, raw, compression=1, drm=0, version=6, encoding=65001, flags=0, declared=None):
    hdr = bytearray(16+228)
    struct.pack_into(">HHIHHH",hdr,0,compression,0,len(raw) if declared is None else declared,len(records),4096,drm)
    hdr[16:20]=b"MOBI"
    struct.pack_into(">IIIII",hdr,20,228,2,encoding,100,version)
    struct.pack_into(">H",hdr,242,flags)
    chunks=[hdr]+records
    offsets=[]; pos=78+8*len(chunks)+2
    for c in chunks: offsets.append(pos); pos+=len(c)
    head=bytearray(78); head[60:68]=b"BOOKMOBI"; struct.pack_into(">H",head,76,len(chunks))
    table=b"".join(struct.pack(">II",o,n) for n,o in enumerate(offsets))
    path.write_bytes(head+table+b"\0\0"+b"".join(chunks))

def fixtures(d):
    import json
    cases={}
    def add_ep(name, expected, change=None):
        cases[name]=expected; epub(d/name,change)
    def add_mo(name, expected, records, raw, **kw):
        cases[name]=expected; mobi(d/name,records,raw,**kw)
    expected="河畔\n雨 声\n\n一\n晨光&海"
    add_ep("spine.epub",expected)
    def setb(s): return lambda fs:fs.update({"Package/b.xhtml":s})
    def opf(before, after): return lambda fs:fs.update({"Package/book.opf":fs["Package/book.opf"].replace(before,after)})
    add_ep("utf16.epub",expected,setb('<html><body><p>河畔</p><p>雨 声</p></body></html>'.encode("utf-16")))
    add_ep("outside.epub","<error>",opf("../Text/page%20a.xhtml","../../outside.xhtml"))
    add_ep("remote.epub","<error>",opf("b.xhtml","https://example.invalid/book.xhtml"))
    add_ep("missing.epub","<error>",opf("b.xhtml","lost.xhtml"))
    add_ep("big.epub","<error>",setb("a"*(4*1024*1024+1)))
    add_ep("dtd.epub","<error>",lambda fs:fs.update({"META-INF/container.xml":'<!DOCTYPE container [<!ENTITY private "not needed">]>'+fs["META-INF/container.xml"]}))
    def encryption(uri): return lambda fs:fs.update({"META-INF/encryption.xml":'<encryption><EncryptedData><CipherData><CipherReference URI="'+uri+'"/></CipherData></EncryptedData></encryption>'})
    add_ep("protected.epub","<error>",encryption("Package/b.xhtml"))
    add_ep("fontonly.epub",expected,encryption("Fonts/font.otf"))
    add_ep("duplicate.epub","<error>")
    with warnings.catch_warnings(), zipfile.ZipFile(d/"duplicate.epub","a") as z:
        warnings.simplefilter("ignore",UserWarning);z.writestr("Package/b.xhtml","dup")
    cases["broken.epub"]="<error>";(d/"broken.epub").write_bytes(b"not a zip")
    raw="<p>春水</p><p>天蓝</p>".encode()
    add_mo("plain.mobi","春水\n天蓝",[raw[:4],raw[4:]],raw)
    # A literal run, overlapping back-reference (abc x3), and compact " Z".
    add_mo("palmdoc.mobi","abcabcabc Z",[b"\x03abc\x80\x1b\xda"],b"abcabcabc Z",compression=2)
    add_mo("cp1252.mobi","It’s fine",[b"It\x92s fine"],b"It\x92s fine",encoding=1252)
    add_mo("overlap.mobi","春水\n天蓝",[raw[:4]+raw[4:6]+b"\x02",raw[4:]+b"\x00"],raw,flags=1)
    add_mo("tail.mobi","day",[b"dayZ\x82"],b"day",flags=2)
    add_mo("protected.mobi","<error>",[raw],raw,drm=1)
    add_mo("kf8.mobi","<error>",[raw],raw,version=8)
    add_mo("huff.mobi","<error>",[raw],raw,compression=17480)
    add_mo("invalid-lz.mobi","<error>",[b"\x80\x0b"],b"abc",compression=2)
    add_mo("incomplete.mobi","<error>",[b"day"],b"days")
    (d/"cases.json").write_text(json.dumps(cases,ensure_ascii=False))
    return len(cases)

if __name__=="__main__":
    with tempfile.TemporaryDirectory() as work:
        d=pathlib.Path(work)
        n=fixtures(d)
        if "--fixtures-only" in sys.argv[2:]:
            assert zipfile.ZipFile(d/"spine.epub").testzip() is None
            print(f"Generated {n} valid/error fixtures (no importer invoked).")
        else:
            runner=d/"FormatSmoke.swift"; runner.write_text(RUNNER)
            subprocess.run(["swiftc",str(SOURCE),str(runner),"-o",str(d/"smoke")],check=True)
            subprocess.run([str(d/"smoke"),str(d)],check=True)

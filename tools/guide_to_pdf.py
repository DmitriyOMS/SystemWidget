"""Руководство пользователя «Системного виджета»: Markdown → оформленный HTML → PDF (через Microsoft Edge).

Запуск из корня проекта SystemWidget:
    python tools/guide_to_pdf.py
Берёт docs/Руководство/Руководство пользователя.md и картинки из img/,
пишет рядом «Руководство пользователя.html» и «Руководство пользователя.pdf».
На обложке — логотип программы и личный логотип автора (img/BD_logo.png), он же —
в конце документа. Снимки окон делает сама программа: SystemWidget.exe --check --snapshot img
(с SYSTEMWIDGET_DATA на чистую папку, чтобы были настройки по умолчанию).
Сторонних библиотек не нужно: понимает ту часть Markdown, что есть в руководстве
(заголовки, абзацы, списки, таблицы, цитаты, картинки, код, ссылки, выделение).
"""
import base64, html, os, re, subprocess, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DOC = ROOT / 'docs' / 'Руководство'
SRC = DOC / 'Руководство пользователя.md'
OUT_HTML = DOC / 'Руководство пользователя.html'
OUT_PDF = DOC / 'Руководство пользователя.pdf'
LOGO = DOC / 'img' / 'logo-256.png'
AUTHOR_LOGO = DOC / 'img' / 'BD_logo.png'
EDGE = [r'C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe',
        r'C:\Program Files\Microsoft\Edge\Application\msedge.exe']


def data_uri(p: Path) -> str:
    return 'data:image/png;base64,' + base64.b64encode(p.read_bytes()).decode()


def slug(text: str) -> str:
    s = re.sub(r'[^\w\s-]', '', text.lower()).strip()
    return re.sub(r'\s+', '-', s)


def inline(t: str) -> str:
    t = html.escape(t, quote=False)
    t = re.sub(r'`([^`]+)`', r'<code>\1</code>', t)
    t = re.sub(r'\*\*(.+?)\*\*', r'<strong>\1</strong>', t)
    t = re.sub(r'(?<![\w*])\*(?!\s)(.+?)(?<!\s)\*(?![\w*])', r'<em>\1</em>', t)
    t = re.sub(r'\[([^\]]+)\]\(([^)]+)\)', r'<a href="\2">\1</a>', t)
    return t


def convert(md: str) -> tuple[str, str, str]:
    lines = md.splitlines()
    out, i = [], 0
    title, subtitle = '', ''
    para: list[str] = []

    def flush():
        if para:
            out.append('<p>' + inline(' '.join(para)) + '</p>')
            para.clear()

    while i < len(lines):
        ln = lines[i]
        s = ln.strip()
        if not s:
            flush(); i += 1; continue
        if s.startswith('# ') and not title:
            title = s[2:]; i += 1; continue
        if s.startswith('*') and s.endswith('*') and not subtitle and not out:
            subtitle = s.strip('*'); i += 1; continue
        if s == '---':
            flush(); i += 1; continue
        m = re.match(r'^(#{2,4}) (.+)$', s)
        if m:
            flush()
            lvl, text = len(m.group(1)), m.group(2)
            if text == 'Содержание':   # своё оглавление делаем на обложке
                i += 1
                while i < len(lines) and (lines[i].strip() == '' or re.match(r'^\d+\.', lines[i].strip())):
                    i += 1
                continue
            out.append(f'<h{lvl} id="{slug(text)}">{inline(text)}</h{lvl}>')
            i += 1; continue
        m = re.match(r'^!\[([^\]]*)\]\(([^)]+)\)$', s)
        if m:
            flush()
            img = DOC / m.group(2)
            out.append(f'<figure><img src="{data_uri(img)}" alt="{html.escape(m.group(1))}">'
                       f'<figcaption>{inline(m.group(1))}</figcaption></figure>')
            i += 1; continue
        if s.startswith('|'):
            flush()
            rows = []
            while i < len(lines) and lines[i].strip().startswith('|'):
                rows.append([c.strip() for c in lines[i].strip().strip('|').split('|')]); i += 1
            head, body = rows[0], [r for r in rows[2:]]
            out.append('<table><thead><tr>' + ''.join(f'<th>{inline(c)}</th>' for c in head) + '</tr></thead><tbody>'
                       + ''.join('<tr>' + ''.join(f'<td>{inline(c)}</td>' for c in r) + '</tr>' for r in body)
                       + '</tbody></table>')
            continue
        if s.startswith('>'):
            flush()
            q = []
            while i < len(lines) and lines[i].strip().startswith('>'):
                q.append(lines[i].strip()[1:].strip()); i += 1
            out.append('<blockquote>' + inline(' '.join(q)) + '</blockquote>')
            continue
        if re.match(r'^(\d+\.|-) ', s):
            flush()
            ordered = s[0].isdigit()
            items: list[str] = []
            while i < len(lines):
                cur = lines[i]
                if re.match(r'^(\d+\.|-) ', cur.strip()) and not cur.startswith('   '):
                    items.append(re.sub(r'^(\d+\.|-) ', '', cur.strip()))
                elif cur.startswith('  ') and cur.strip() and items:
                    items[-1] += ' ' + cur.strip()
                else:
                    break
                i += 1
            tag = 'ol' if ordered else 'ul'
            out.append(f'<{tag}>' + ''.join(f'<li>{inline(x)}</li>' for x in items) + f'</{tag}>')
            continue
        para.append(s); i += 1
    flush()
    return title, subtitle, '\n'.join(out)


CSS = """
@page { size: A4; margin: 18mm 18mm 20mm 18mm;
  @bottom-center { content: counter(page); font: 9pt 'Segoe UI'; color: #8590a3; } }
@page :first { @bottom-center { content: none; } }
* { box-sizing: border-box; }
html { -webkit-print-color-adjust: exact; print-color-adjust: exact; }
body { font-family: 'Segoe UI', sans-serif; font-size: 10.5pt; line-height: 1.55; color: #1B202A; margin: 0; }
h1, h2, h3 { font-family: 'Segoe UI Semibold', 'Segoe UI', sans-serif; font-weight: 600; color: #121722; }
h2 { font-size: 19pt; margin: 26pt 0 10pt; padding-top: 4pt; break-after: avoid; }
.cover + h2 { margin-top: 0; }
h2::before { content: ''; display: block; width: 36pt; height: 3pt; background: #1268D6; border-radius: 2pt; margin-bottom: 10pt; }
h3 { font-size: 13pt; margin: 16pt 0 6pt; break-after: avoid; }
p { margin: 0 0 7pt; }
ul, ol { margin: 0 0 9pt; padding-left: 18pt; }
li { margin: 0 0 3pt; }
li::marker { color: #1268D6; }
a { color: #1268D6; text-decoration: none; }
code { font-family: 'Cascadia Mono', Consolas, monospace; font-size: 9pt; background: #EEF1F6; padding: 0.5pt 4pt; border-radius: 3pt; }
strong { font-weight: 600; }
table { width: 100%; border-collapse: collapse; margin: 6pt 0 12pt; font-size: 9.5pt; break-inside: avoid; }
th { text-align: left; font-weight: 600; background: #EEF1F6; padding: 6pt 8pt; border-bottom: 1px solid #D6DDE8; }
td { padding: 6pt 8pt; border-bottom: 1px solid #E6EAF1; vertical-align: top; }
blockquote { margin: 10pt 0 12pt; padding: 9pt 12pt; background: #EAF2FD; border-left: 3pt solid #1268D6; border-radius: 0 6pt 6pt 0; break-inside: avoid; }
figure { margin: 10pt 0 14pt; break-inside: avoid; text-align: center; }
figure img { max-width: 100%; max-height: 190mm; border: 1px solid #D6DDE8; border-radius: 6pt; }
figcaption { font-size: 8.5pt; color: #5A6478; margin-top: 4pt; }
.cover { height: 257mm; display: flex; flex-direction: column; justify-content: space-between; }
.cover-top { padding-top: 30mm; }
.cover .app { width: 30mm; height: 30mm; }
.cover h1 { font-size: 34pt; margin: 12mm 0 4mm; line-height: 1.15; }
.cover .sub { font-size: 12pt; color: #5A6478; }
.cover .bar { width: 60pt; height: 4pt; background: #1268D6; border-radius: 2pt; margin: 8mm 0; }
.cover .lead { font-size: 11pt; max-width: 140mm; color: #343B48; }
.toc { border-top: 1px solid #D6DDE8; padding-top: 6mm; columns: 2; column-gap: 12mm; font-size: 10pt; }
.toc a { display: block; color: #1B202A; padding: 2pt 0; break-inside: avoid; }
.toc span { color: #1268D6; display: inline-block; width: 16pt; }
.author { display: flex; align-items: center; gap: 6mm; border-top: 1px solid #D6DDE8; margin-top: 7mm; padding-top: 6mm; }
.author img { width: 24mm; height: 24mm; }
.author .label { font-size: 8.5pt; color: #5A6478; text-transform: uppercase; letter-spacing: 1.5pt; }
.author .name { font-size: 11pt; color: #1B202A; }
.signature { margin-top: 24mm; text-align: center; break-inside: avoid; }
h2[id$="о-программе"] { break-before: page; }
.signature img { width: 40mm; height: 40mm; }
.signature div { font-size: 8.5pt; color: #5A6478; text-transform: uppercase; letter-spacing: 1.5pt; margin-top: 3mm; }
"""


def main():
    # --public: version for publishing, without the author's personal logo
    # (the logo file is kept out of the git repository; without it the guide is built the same way).
    public = '--public' in sys.argv
    with_author = not public and AUTHOR_LOGO.exists()
    out_html, out_pdf = OUT_HTML, OUT_PDF
    if public:
        out_dir = ROOT / 'artifacts'
        out_dir.mkdir(exist_ok=True)
        out_html, out_pdf = out_dir / 'guide-public.html', out_dir / 'SystemWidget-Guide.pdf'
    md = SRC.read_text(encoding='utf-8')
    title, subtitle, body = convert(md)
    heads = re.findall(r'<h2 id="([^"]+)">(.+?)</h2>', body)
    lead = re.search(r'<p>(.+?)</p>', body).group(1)
    body = body.replace(f'<p>{lead}</p>', '', 1)    # вступление — на обложку
    name, _, rest = title.partition(' — ')
    cover_title = inline(name) + ('<br>' + inline(rest[:1].upper() + rest[1:]) if rest else '')
    toc = ''.join(f'<a href="#{a}"><span>{n}</span>{re.sub(r"^\d+\. ", "", t)}</a>'
                  for n, (a, t) in enumerate(heads, 1))
    author_block = signature = ''
    if with_author:
        author = data_uri(AUTHOR_LOGO)
        author_block = (f'<div class="author"><img src="{author}" alt="BD"><div><div class="label">Разработка и дизайн</div>'
                        f'<div class="name">Системный виджет · {inline(subtitle.split(" · ")[0])}</div></div></div>')
        signature = f'<div class="signature"><img src="{author}" alt="BD"><div>Разработка и дизайн</div></div>'
    page = f"""<!doctype html><html lang="ru"><head><meta charset="utf-8"><title>{html.escape(title)}</title>
<style>{CSS}</style></head><body>
<section class="cover"><div class="cover-top"><img class="app" src="{data_uri(LOGO)}" alt="">
<h1>{cover_title}</h1><div class="sub">{inline(subtitle)}</div>
<div class="bar"></div><div class="lead">{lead}</div></div>
<div><nav class="toc">{toc}</nav>{author_block}</div></section>
{body}
{signature}
</body></html>"""
    out_html.write_text(page, encoding='utf-8')
    edge = next((e for e in EDGE if os.path.exists(e)), None)
    if not edge:
        sys.exit('Microsoft Edge не найден — откройте HTML и распечатайте в PDF вручную.')
    subprocess.run([edge, '--headless=new', '--disable-gpu', '--no-pdf-header-footer',
                    f'--print-to-pdf={out_pdf}', out_html.as_uri()], check=True, timeout=120,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    print('HTML:', out_html)
    print('PDF :', out_pdf, out_pdf.stat().st_size, 'байт')


if __name__ == '__main__':
    main()

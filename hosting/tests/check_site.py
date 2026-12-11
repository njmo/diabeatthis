"""Validate the public, bilingual static marketing site without network access."""
from html.parser import HTMLParser
from pathlib import Path
import struct
import unittest
from urllib.parse import urlsplit, unquote

PUBLIC = Path(__file__).resolve().parent.parent / 'public'
PAGES = ('index.html', 'en/index.html', 'privacy/index.html', 'en/privacy/index.html')


class Page(HTMLParser):
    def __init__(self, file):
        super().__init__(convert_charrefs=True)
        self.file = file
        self.ids = []
        self.links = []
        self.images = []
        self.metadata = {}
        self.locales = {}
        self.scripts = []
        self.feed(file.read_text(encoding='utf-8'))

    def handle_starttag(self, tag, attrs):
        attr = dict(attrs)
        if 'id' in attr:
            self.ids.append(attr['id'])
        if 'href' in attr:
            self.links.append(attr['href'])
        if 'src' in attr:
            self.links.append(attr['src'])
        if tag == 'img':
            self.images.append(attr)
        if tag == 'meta' and 'property' in attr:
            self.metadata[attr['property']] = attr.get('content')
        if tag == 'link' and attr.get('rel') == 'alternate':
            self.locales[attr['hreflang']] = attr['href']
        if tag == 'script' and 'src' in attr:
            self.scripts.append(attr['src'])


def resolve(page, url):
    parts = urlsplit(url)
    if parts.scheme or parts.netloc:
        return None, None
    fragment = unquote(parts.fragment)
    path = unquote(parts.path)
    if not path:
        return page.file, fragment
    target = PUBLIC / path.lstrip('/') if path.startswith('/') else page.file.parent / path
    if target.is_dir():
        target = target / 'index.html'
    return target, fragment


class StaticSite(unittest.TestCase):
    def test_links_images_and_unique_ids(self):
        for rel in PAGES:
            page = Page(PUBLIC / rel)
            with self.subTest(page=rel):
                self.assertEqual(len(page.ids), len(set(page.ids)))
                for url in page.links:
                    target, fragment = resolve(page, url)
                    if target is None:
                        continue
                    self.assertTrue(target.is_file(), f'{rel}: missing {url}')
                    if fragment:
                        self.assertIn(fragment, Page(target).ids, f'{rel}: missing anchor {url}')
                for image in page.images:
                    self.assertIn('alt', image)
                    self.assertIn('width', image)
                    self.assertIn('height', image)
                for script in page.scripts:
                    self.assertTrue(script.startswith('/'), 'Scripts must be local')

    def test_marketing_metadata_and_pages(self):
        for lang, rel, root in [('pl', 'index.html', '/'), ('en', 'en/index.html', '/en/')]:
            page = Page(PUBLIC / rel)
            self.assertEqual(page.metadata['og:url'], f'https://diabeatthis.app{root}')
            self.assertEqual(page.locales['pl'], 'https://diabeatthis.app/')
            self.assertEqual(page.locales['en'], 'https://diabeatthis.app/en/')
            self.assertEqual(page.metadata['og:image'], f'https://diabeatthis.app/share-{lang}.png')
            image = (PUBLIC / f'share-{lang}.png').read_bytes()
            self.assertEqual(image[:8], b'\x89PNG\r\n\x1a\n')
            self.assertEqual(struct.unpack('>II', image[16:24]), (1200, 630))
            self.assertTrue({'how-it-works', 'family', 'join', 'photo'}.issubset(page.ids))
            self.assertTrue({'scene-1', 'scene-2', 'scene-3', 'scene-4'}.issubset(page.ids))
            self.assertIn('https://github.com/njmo/diabeatthis', page.links)
            for invite in (
                'https://groups.google.com/g/diabeatthis-alpha',
                'https://play.google.com/apps/testing/pl.diabeatthis.app',
                'https://play.google.com/store/apps/details?id=pl.diabeatthis.app',
                'https://testflight.apple.com/join/tkaDcf9a',
            ):
                self.assertIn(invite, page.links)
            self.assertTrue({'decisions', 'integration'}.issubset(page.ids))


if __name__ == '__main__':
    unittest.main()

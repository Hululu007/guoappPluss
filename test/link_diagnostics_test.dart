import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:duanju_app/link_diagnostics.dart';

void main() {
  group('classifyLinkContent', () {
    test('json / html / zip / empty / text', () {
      expect(classifyLinkContent(utf8.encode('{"a":1}'), ''), 'json');
      expect(classifyLinkContent(utf8.encode(' [1,2]'), ''), 'json');
      expect(
        classifyLinkContent(utf8.encode('<!DOCTYPE html><html>'), ''),
        'html',
      );
      expect(classifyLinkContent(const [0x50, 0x4B, 3, 4], ''), 'zip');
      expect(classifyLinkContent(const [], ''), 'empty');
      expect(classifyLinkContent(utf8.encode('hello world'), ''), 'text');
    });
  });

  group('linkRoutes', () {
    test('github raw expands mirrors and jsdelivr, deduped', () {
      final routes = linkRoutes(
        'https://raw.githubusercontent.com/guoapp-modules/index/main/index.json',
      );
      expect(routes.first, contains('raw.githubusercontent.com'));
      expect(routes.any((r) => r.contains('gh-proxy')), isTrue);
      expect(routes.any((r) => r.contains('cdn.jsdelivr.net')), isTrue);
      expect(routes.toSet().length, routes.length);
    });

    test('non-github keeps original plus alternates', () {
      final routes = linkRoutes('https://example.com/a.json', [
        'https://example.org/b.json',
      ]);
      expect(routes, [
        'https://example.com/a.json',
        'https://example.org/b.json',
      ]);
    });
  });
}

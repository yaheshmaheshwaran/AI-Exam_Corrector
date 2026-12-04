import 'package:flutter_test/flutter_test.dart';

import 'package:exam_corrector/domain/evidence.dart';
import 'package:exam_corrector/domain/exam_document.dart';
import 'package:exam_corrector/domain/page_region.dart';
import 'package:exam_corrector/scanning/scan_mapper.dart';

import 'scan_fixtures.dart';

void main() {
  const ExamPage page = ExamPage(pageId: 'doc:p2', pageNumber: 2, width: 1653, height: 2339);

  test('every reader line becomes a region, in the reader\'s order, with its text unchanged', () {
    final ScannedPage scanned = ScanMapper.page(answerPage(), page);
    final List<String> texts = <String>[
      for (final PageRegion r in scanned.regions) r.detectedText ?? '',
    ];
    expect(texts.first, 'SECTION - C');
    expect(texts[1], '21. b) Embedded Systems:');
    expect(texts.indexOf('i) Microprocessor.'), lessThan(texts.indexOf('ii) Microcontroller')));
    expect(scanned.regions.map((PageRegion r) => r.readingOrder), orderedEquals(List<int>.generate(texts.length, (int i) => i)));
    expect(scanned.model, 'nanonets/Nanonets-OCR2-3B');
  });

  test('struck words come back in ~~ ~~ and misspelling flags point at the word', () {
    final ScannedPage scanned = ScanMapper.page(answerPage(), page);
    final HandwritingReading reading = scanned.handwriting['doc:p2:s2']!.readings.single;
    expect(reading.text, 'Definition: An embedded system has no ~~extra~~ parts.');
    expect(reading.source, ReadingSource.ocrServer);
    final UncertainSpan flag = reading.uncertainSpans.single;
    expect(reading.text.substring(flag.start!, flag.end!), 'Definition');
  });

  test('the footer is kept but not read as writing; an unplaced line sits under the one before', () {
    final ScannedPage scanned = ScanMapper.page(answerPage(), page);
    final PageRegion footer = scanned.regions.firstWhere((PageRegion r) => r.type == RegionType.footer);
    expect(scanned.handwriting.containsKey(footer.regionId), isFalse);
    final PageRegion unplaced = scanned.regions.firstWhere((PageRegion r) => r.detectedText == 'ii) Microcontroller');
    expect(unplaced.confidence, ScanMapper.unplaced);
    expect(unplaced.box.y, greaterThan(0.28));
  });

  test('a drawing and a missed row are placed among the lines by height; the facing page is dropped', () {
    final ScannedPage scanned = ScanMapper.page(answerPage(), page);
    final List<RegionType> types = <RegionType>[for (final PageRegion r in scanned.regions) r.type];
    final int diagram = types.indexOf(RegionType.diagram);
    final int missed = scanned.regions.indexWhere((PageRegion r) => r.detectedText == 'iii) I/O devices');
    final int footer = types.indexOf(RegionType.footer);
    expect(diagram, greaterThan(0));
    expect(missed, greaterThan(diagram));
    expect(footer, greaterThan(missed));
    expect((scanned.visuals.values.single as DiagramEvidence).labels, <String>['Sensors', 'Processor']);
    expect(scanned.handwriting[scanned.regions[missed].regionId]!.readings.single.confidence, ScanMapper.missed);
    expect(scanned.regions.length, 8);       // 6 lines + diagram + missed row; no edge row
  });

  test('a typed page becomes plain text with table rows on their own lines', () {
    final String text = ScanMapper.typedText(<String, Object?>{
      'markdown': 'Section-A (10X1=10 Marks)\n<table><tr><td>1</td><td>An embedded system is &amp; ...</td>'
          '<td>R</td></tr><tr><td>2</td><td>The processor</td></tr></table>\n<page_number>1</page_number>',
    });
    expect(text.split('\n'), contains(startsWith('1   An embedded system is & ...')));
    expect(text, isNot(contains('<')));
    expect(text, isNot(contains('page_number')));
  });

  test('a copied section heading belongs to no answer; a signature and missed ink are check-only', () {
    final ScannedPage scanned = ScanMapper.page(answerPage(), page);
    final PageRegion heading = scanned.regions.first;
    expect(heading.type, RegionType.header);
    final PageRegion missedRow = scanned.regions.firstWhere((PageRegion r) => r.detectedText == 'iii) I/O devices');
    expect(missedRow.origin, RegionOrigin.checkOnly);

    final ScannedPage signed = ScanMapper.page(<String, Object?>{
      'lines': <Object?>[
        <String, Object?>{'kind': 'text', 'text': '10. Answer: HC-SR04.', 'box': <double>[0.1, 0.4, 0.6, 0.42]},
        <String, Object?>{'kind': 'signature', 'text': 'A', 'box': <double>[0.05, 0.5, 0.1, 0.52]},
      ],
    }, page);
    expect(signed.regions.last.origin, RegionOrigin.checkOnly);
    expect(signed.handwriting.containsKey(signed.regions.last.regionId), isTrue);
    expect(ScanMapper.sectionHeading.hasMatch('SECTION - ~~B~~C'), isTrue);
    expect(ScanMapper.sectionHeading.hasMatch('Section-B.'), isTrue);
    expect(ScanMapper.sectionHeading.hasMatch('Sensors are the input source.'), isFalse);
  });

  test("a drawing goes where the reader wrote it, even when a line's place on the page is wrong", () {
    final ScannedPage scanned = ScanMapper.page(<String, Object?>{
      'markdown': '13.\n<mermaid>\ngraph TD\n A[Sensor] --> B[Light]\n</mermaid>\n14.\n<mermaid>\ngraph TD\n A[Soil] --> B[Pump]\n</mermaid>',
      'lines': <Object?>[
        <String, Object?>{'kind': 'text', 'text': '13.', 'box': <double>[0.02, 0.39, 0.3, 0.42]},
        // Placed at the foot of the page by mistake.
        <String, Object?>{'kind': 'text', 'text': '14.', 'box': <double>[0.12, 0.83, 0.5, 0.86]},
      ],
      'diagrams': <Object?>[
        <String, Object?>{'kind': 'mermaid', 'text': 'graph TD\n A[Sensor] --> B[Light]', 'box': <double>[0.18, 0.38, 0.37, 0.64]},
        <String, Object?>{'kind': 'mermaid', 'text': 'graph TD\n A[Soil] --> B[Pump]', 'box': <double>[0.09, 0.67, 0.66, 0.87]},
      ],
    }, page);
    expect(scanned.regions.map((PageRegion r) => r.type == RegionType.diagram ? 'D' : r.detectedText),
        <String?>['13.', 'D', '14.', 'D']);
    expect((scanned.visuals.values.last as DiagramEvidence).labels, <String>['Soil', 'Pump']);
  });
}

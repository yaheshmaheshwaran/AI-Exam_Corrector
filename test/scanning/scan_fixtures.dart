import 'package:exam_corrector/domain/json_read.dart';

/// A page as the OCR server returns it (`scan:v1`), shaped like page 2 of the
/// real IoT script: a margin label, the student's own list, a struck word, a
/// corrected spelling, a drawing and a row the reader left out.
JsonMap answerPage({String label = '21. b) Embedded Systems:'}) => <String, Object?>{
      'schema': 'scan:v1',
      'models': <String, Object?>{'text': 'nanonets/Nanonets-OCR2-3B'},
      'blank': false,
      'lines': <Object?>[
        <String, Object?>{
          'kind': 'heading', 'text': 'SECTION - C', 'box': <double>[0.3, 0.10, 0.6, 0.12], 'match': 0.9,
          'struck_by_reader': <Object?>[], 'possible_misspellings': <Object?>[], 'rows': <Object?>[],
        },
        <String, Object?>{
          'kind': 'text', 'text': label, 'box': <double>[0.06, 0.15, 0.7, 0.17], 'match': 0.85,
          'struck_by_reader': <Object?>[], 'possible_misspellings': <Object?>[], 'rows': <Object?>[],
        },
        <String, Object?>{
          'kind': 'text', 'text': 'Definition: An embedded system has no extra parts.',
          'box': <double>[0.15, 0.19, 0.9, 0.24], 'match': 0.8,
          'struck_by_reader': <Object?>[<String, Object?>{'start': 38, 'end': 43}],
          'possible_misspellings': <Object?>[<String, Object?>{'start': 0, 'end': 10}],
          'rows': <Object?>[<double>[0.15, 0.19, 0.9, 0.21], <double>[0.15, 0.22, 0.6, 0.24]],
        },
        <String, Object?>{
          'kind': 'text', 'text': 'i) Microprocessor.', 'box': <double>[0.2, 0.26, 0.5, 0.28], 'match': 0.7,
          'struck_by_reader': <Object?>[], 'possible_misspellings': <Object?>[], 'rows': <Object?>[],
        },
        <String, Object?>{
          'kind': 'text', 'text': 'ii) Microcontroller', 'box': null, 'match': 0.0,
          'struck_by_reader': <Object?>[], 'possible_misspellings': <Object?>[], 'rows': <Object?>[],
        },
        <String, Object?>{
          'kind': 'footer', 'text': 'Page No. 2', 'box': <double>[0.4, 0.95, 0.6, 0.97], 'match': 0.9,
          'struck_by_reader': <Object?>[], 'possible_misspellings': <Object?>[], 'rows': <Object?>[],
        },
      ],
      'diagrams': <Object?>[
        <String, Object?>{
          'kind': 'mermaid', 'text': 'graph TD\n A[Sensors] --> B[Processor]', 'box': <double>[0.3, 0.5, 0.6, 0.7],
        },
      ],
      'missed_rows': <Object?>[
        <String, Object?>{'box': <double>[0.2, 0.8, 0.5, 0.82], 'check_text': 'iii) I/O devices'},
      ],
      'edge_rows': <Object?>[<double>[0.0, 0.3, 0.03, 0.32]],
      'warnings': <Object?>['replayed from saved result page-02', '1 line(s) could not be placed on the page'],
    };

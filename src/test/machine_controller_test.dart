import 'dart:typed_data';

import 'package:embroidery_communicator/domain/models/embroidery_file.dart';
import 'package:embroidery_communicator/domain/models/enums.dart';
import 'package:embroidery_communicator/protocol/design_cipher.dart';
import 'package:embroidery_communicator/protocol/machine_controller.dart';
import 'package:embroidery_communicator/protocol/protocol_timing.dart';
import 'package:embroidery_communicator/protocol/serial_protocol_engine.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_machine.dart';

void main() {
  late FakeMachine machine;
  late SerialProtocolEngine engine;
  late MachineController controller;

  setUp(() async {
    machine = FakeMachine();
    await machine.open();
    engine = SerialProtocolEngine(machine, timing: ProtocolTiming.fast);
    engine.attach();
    controller = MachineController(engine, timing: ControllerTiming.fast);
  });

  tearDown(() async {
    await engine.detach();
    await machine.close();
  });

  void putBytes(int addr, List<int> bytes) {
    for (var i = 0; i < bytes.length; i++) {
      machine.memory[addr + i] = bytes[i];
    }
  }

  int putStr(int addr, String s) {
    for (var i = 0; i < s.length; i++) {
      machine.memory[addr + i] = s.codeUnitAt(i);
    }
    machine.memory[addr + s.length] = 0x00;
    return addr + s.length + 1;
  }

  void setSewingMode() => putBytes(0x57FF80, [0xB4, 0xA5]);

  group('data block builders', () {
    test('createMainDataBlock appends terminator and lengths', () {
      final file = EmbroideryFile(
        fileName: 'x',
        fileData: Uint8List.fromList([1, 2, 3, 4]),
      );
      final block = controller.createMainDataBlock(file);

      expect(block.length, 176 + 6); // 4 data + 0x80 0x81 terminator
      expect(block.sublist(168, 172), [0, 0, 0, 6]); // data length
      expect(block.sublist(172, 176), [0, 0, 0, 0]); // extra length
      expect(block.sublist(176), [1, 2, 3, 4, 0x80, 0x81]);
    });

    test('createMainDataBlock keeps an existing terminator', () {
      final file = EmbroideryFile(
        fileName: 'x',
        fileData: Uint8List.fromList([9, 9, 0x80, 0x81]),
      );
      final block = controller.createMainDataBlock(file);
      expect(block.length, 176 + 4);
      expect(block.sublist(168, 172), [0, 0, 0, 4]);
    });

    test('createPreviewDataBlock has the fixed header', () {
      final file = EmbroideryFile(
        fileName: 'x',
        previewImageData: Uint8List(558),
      );
      final block = controller.createPreviewDataBlock(file);
      expect(block.length, 174 + 558);
      expect(block.sublist(0, 5), [0x00, 0x00, 0x09, 0x3E, 0xFF]);
    });
  });

  group('low-level operations', () {
    test('invokeFunction succeeds when status reads 0x0002', () async {
      final result = await controller.invokeFunction(0x00A1);
      expect(result.success, isTrue);
    });

    test('getCurrentSessionMode detects sewing vs embroidery', () async {
      setSewingMode();
      expect(await controller.getCurrentSessionMode(),
          SessionMode.sewingMachine);

      putBytes(0x57FF80, [0x00, 0xCE]);
      expect(await controller.getCurrentSessionMode(),
          SessionMode.embroideryModule);
    });

    test('readFirmwareInfo parses version, language, manufacturer, date',
        () async {
      setSewingMode();
      var addr = putStr(0x200100, 'V03.01');
      addr = putStr(addr, 'English');
      addr = putStr(addr, 'Bernina');
      putStr(addr, 'July 98');

      final info = await controller.readFirmwareInfo();
      expect(info, isNotNull);
      expect(info!.mode, SessionMode.sewingMachine);
      expect(info.version, 'V03.01');
      expect(info.language, 'English');
      expect(info.manufacturer, 'Bernina');
      expect(info.date, 'July 98');
    });

    test('reads module identity when its large-read response is short',
        () async {
      putBytes(0x57FF80, [0x00, 0xCE]); // Embroidery module mode.
      machine.largeReadByteLimit = 145; // Length observed in the hardware log.
      var addr = putStr(0x200100, 'SRMV03.02');
      addr = putStr(addr, 'Fritz Gegauf AG');
      putStr(addr, 'Dec 01');

      final info = await controller.readFirmwareInfo();

      expect(info, isNotNull);
      expect(info!.mode, SessionMode.embroideryModule);
      expect(info.version, 'SRMV03.02');
      expect(info.manufacturer, 'Fritz Gegauf AG');
      expect(info.date, 'Dec 01');
      expect(info.pcCardInserted, isFalse);
      expect(machine.commandLog, contains('R200100'));
      expect(machine.commandLog, contains('R200120'));
      expect(machine.commandLog, contains('R200140'));
      expect(machine.commandLog, isNot(contains('N200100')));
    });
  });

  group('file operations', () {
    test('readEmbroideryFiles lists names and attributes', () async {
      setSewingMode();
      putBytes(0x024080, [3]); // file count
      putBytes(0x0240B9, [0xA4, 0xA4, 0x86]); // attributes
      putStr(0x0240D5, 'File1');
      putStr(0x0240D5 + 32, 'File2');
      putStr(0x0240D5 + 64, 'File3');

      final files = await controller
          .readEmbroideryFiles(StorageLocation.embroideryModuleMemory);

      expect(files, isNotNull);
      expect(files!.length, 3);
      expect(files.map((f) => f.fileName), ['File1', 'File2', 'File3']);
      expect(files[2].fileAttributes, 0x86);
      expect(files[2].isMemory, isTrue);
    });

    test('short N module lists names and complete previews after one N failure', () async {
      putBytes(0x57FF80, [0x00, 0xCE]);
      machine.largeReadByteLimit = 145;
      putStr(0x200100, 'SRMV03.02');
      putBytes(0x024080, [2]);
      putBytes(0x0240B9, [0xA4, 0xA4]);
      putStr(0x0240D5, 'First');
      putStr(0x0240D5 + 32, 'Second');
      final preview = List.generate(558, (i) => (i * 13) & 0xFF);
      putBytes(0x02452E, preview);
      putBytes(0x02452E + 558, preview.reversed.toList());

      final files = await controller.readEmbroideryFiles(
        StorageLocation.embroideryModuleMemory,
        loadPreviews: true,
      );

      expect(files, isNotNull);
      expect(files!.map((f) => f.fileName), ['First', 'Second']);
      expect(files[0].previewImageData, preview);
      expect(files[1].previewImageData, preview.reversed);
      expect(machine.commandLog.where((c) => c.startsWith('N')).length, 1);
    });

    test('healthy module listing and previews keep using N reads', () async {
      putBytes(0x57FF80, [0x00, 0xCE]);
      putStr(0x200100, 'SRMV03.02');
      putBytes(0x024080, [2]);
      putStr(0x0240D5, 'First');
      putStr(0x0240D5 + 32, 'Second');

      final files = await controller.readEmbroideryFiles(
        StorageLocation.embroideryModuleMemory, loadPreviews: true,
      );

      expect(files, hasLength(2));
      expect(files!.every((f) => f.previewImageData?.length == 558), isTrue);
      expect(machine.commandLog, contains('N0240D5'));
      expect(machine.commandLog, contains('N02452E'));
      expect(machine.commandLog, isNot(contains('R02452E')));
    });

    test('short N module downloads a design across block boundaries', () async {
      putBytes(0x57FF80, [0x00, 0xCE]);
      machine.largeReadByteLimit = 145;
      putStr(0x200100, 'SRMV03.02');
      putBytes(0x024080, [1]);
      final data = List.generate(300, (i) => (i * 7) & 0xFF);
      putBytes(0x028F40, [0, 0, 1, 44, 0, 0, 0, 0]);
      putBytes(0x028F48, data);

      final file = await controller.readEmbroideryFile(
        StorageLocation.embroideryModuleMemory, 0,
      );

      expect(file, isNotNull);
      expect(file!.fileData, data);
    });

    group('module firmware 1.xx', () {
      // What SRMV01.48 does: no storage selection and no third page (the
      // function is left pending, 0x0001), and every table lower in memory.
      void v1Module({int files = 3}) {
        setSewingMode();
        putStr(0x200100, 'SRMV01.48 ');
        putBytes(0xFFFED9, [0x81]); // a card is in
        machine.functionStatus = (function) =>
            const {0x00A1, 0x0051, 0x00C1}.contains(function) ? 0x0001 : null;
        putBytes(0x024000, [files]);
        putBytes(0x024039, List.filled(files, 0xA4)..[0] = 0xAC);
        for (var i = 0; i < files; i++) {
          putStr(0x024055 + 32 * i, 'Card${i + 1}');
          putBytes(0x0244AE + 0x22E * i, List.filled(0x22E, i + 1));
        }
      }

      test('the layout is chosen from the version', () {
        expect(ModuleLayout.forVersion(0x0148), same(ModuleLayout.v1));
        expect(ModuleLayout.forVersion(0x0208), same(ModuleLayout.v2));
        expect(ModuleLayout.forVersion(0x0301), same(ModuleLayout.v2));
        expect(ModuleLayout.forVersion(0), same(ModuleLayout.v2));
      });

      test('lists the PC card from the 1.xx tables, with previews', () async {
        v1Module();
        final files = await controller.readEmbroideryFiles(
            StorageLocation.pcCard,
            loadPreviews: true);

        expect(files, isNotNull);
        expect(files!.map((f) => f.fileName), ['Card1', 'Card2', 'Card3']);
        expect(files.map((f) => f.fileAttributes), [0xAC, 0xA4, 0xA4]);
        expect(files[1].previewImageData, List.filled(0x22E, 2));
        // Page 1, load directory, end session -- and no storage selection.
        expect(machine.functionLog, [0x0031, 0x0021, 0x0101]);
        // Argument 1 at its 1.xx address; nothing at the later firmware's.
        expect(machine.memory[0x020152], 0x01);
        expect(machine.memory.containsKey(0x0201DC), isFalse);
        expect(machine.memory.containsKey(0x0201E1), isFalse);
      });

      test('module memory cannot be asked for, and nothing is sent for it',
          () async {
        v1Module();
        final files = await controller
            .readEmbroideryFiles(StorageLocation.embroideryModuleMemory);
        expect(files, isEmpty);
        expect(machine.functionLog, [0x0101]);
      });

      test('stops after the second page', () async {
        v1Module(files: 60);
        final files =
            await controller.readEmbroideryFiles(StorageLocation.pcCard);
        expect(files!.length, 54);
        expect(machine.functionLog, [0x0031, 0x0021, 0x0061, 0x0101]);
      });

      test('downloads a design from the 1.xx transfer block', () async {
        v1Module();
        putBytes(0x028E70, [0, 0, 0, 4, 0, 0, 0, 0]);
        putBytes(0x028E78, [0xAA, 0xBB, 0x80, 0x81]);
        final file =
            await controller.readEmbroideryFile(StorageLocation.pcCard, 1);
        expect(file, isNotNull);
        expect(file!.fileData, [0xAA, 0xBB, 0x80, 0x81]);
        expect(machine.memory[0x020152], 0x02);
        expect(machine.functionLog, [0x0061, 0x0021, 0x0401, 0x0101]);
      });

      /// A card as SRMV01.48 sees it: a header, a directory, and the files
      /// one after the other in pages of 256 bytes, the first of them [names].
      List<int> stored(List<String> names, {int directory = 0x10}) {
        const card = 0x400000;
        void put32(int a, int v) =>
            putBytes(a, [v >> 24, v >> 16 & 0xFF, v >> 8 & 0xFF, v & 0xFF]);
        putBytes(card, List.filled(0x40, 0));
        putStr(card + 8, 'BERNINA EMBROIDERY 07.02.1');
        put32(card + 0x2D, names.length);
        put32(card + 0x31, directory);
        var at = 0x2000;
        for (var i = 0; i < names.length; i++) {
          final record = card + directory * 0x100 + 0x40 * i;
          putBytes(record, List.filled(0x40, 0));
          put32(record + 2, at);
          putStr(record + 0x1E, names[i]);
          at += 0x200 * (i + 1);
        }
        for (var a = 0x2000; a < at; a++) {
          machine.memory[card + a] = (a * 7 + a ~/ 256) & 0xFF;
        }
        // The last file says it is one page long, and it is longer.
        put32(card + at - 0x200 * names.length, 0xF0);
        putBytes(card + at, List.filled(0x200, 0xFF));
        return [
          for (var a = 0x2000; a < at; a++) machine.memory[card + a]!,
        ];
      }

      test('reads an alphabet as it is on the card', () async {
        v1Module();
        for (final directory in [0x10, 0x18]) {
          final all = stored(['Card1', 'Card2', 'Card3'], directory: directory);
          for (final (id, from, to) in [
            (0, 0, 0x200),
            (1, 0x200, 0x600),
            (2, 0x600, 0xC00),
          ]) {
            final seen = <(int, int)>[];
            final data = await controller.readStoredFile(
              StorageLocation.pcCard,
              EmbroideryFile(fileId: id, fileName: 'Card${id + 1}'),
              progress: (read, total) => seen.add((read, total)),
            );
            expect(controller.readFileError, isNull);
            expect(data, all.sublist(from, to));
            expect(seen.last, (to - from, to - from));
          }
        }
        // The module is not asked to load anything.
        expect(machine.functionLog, everyElement(0x0101));
      });

      test('finds an alphabet by its name if the numbers differ', () async {
        v1Module();
        final all = stored(['Gone', 'Zurich v45', 'Card3']);
        final data = await controller.readStoredFile(
          StorageLocation.pcCard,
          EmbroideryFile(fileId: 0, fileName: 'Zurich v45'),
        );
        expect(data, all.sublist(0x200, 0x600));
        expect(
          await controller.readStoredFile(
            StorageLocation.pcCard,
            EmbroideryFile(fileId: 0, fileName: 'Lisa'),
          ),
          isNull,
        );
        expect(controller.readFileError, 'not in the storage directory');
      });

      test('says why an alphabet could not be read', () async {
        v1Module();
        final file = EmbroideryFile(fileId: 0, fileName: 'Card1');
        Future<String?> why() async {
          expect(
            await controller.readStoredFile(StorageLocation.pcCard, file),
            isNull,
          );
          return controller.readFileError;
        }

        putBytes(0x400000, List.filled(0x40, 0xFF));
        expect(await why(), 'the storage is not laid out as expected');
        stored(['Card1', 'Card2']);
        machine.checksumDelta = 1;
        expect(await why(), startsWith('storage header: '));
        machine.checksumDelta = 0;
        putBytes(0xFFFED9, [0x82]);
        expect(await why(), 'the module reports no card (0x82)');
        // Module memory cannot be reached with this firmware.
        expect(
          await controller.readStoredFile(
            StorageLocation.embroideryModuleMemory,
            file,
          ),
          isNull,
        );
        expect(controller.readFileError, 'no access to this storage');
      });

      test('reads one preview from the 1.xx address', () async {
        v1Module();
        final preview = await controller.readEmbroideryFilePreview(
            StorageLocation.pcCard, 2);
        expect(preview, List.filled(0x22E, 3));
      });

      test('uploads and deletes are refused without touching the card',
          () async {
        v1Module();
        final file = EmbroideryFile(
          fileName: 'D',
          fileData: Uint8List.fromList([0xAA, 0xBB, 0x80, 0x81]),
          previewImageData: Uint8List(558),
        );
        final written =
            await controller.writeEmbroideryFile(file, StorageLocation.pcCard);
        expect(written.success, isFalse);
        expect(written.errorMessage, contains('1.xx'));
        expect(
            await controller.deleteEmbroideryFile(StorageLocation.pcCard, 0),
            isFalse);
        expect(machine.functionLog.toSet(), {0x0101});
        expect(machine.memory.containsKey(0x028DC8), isFalse);
        expect(machine.memory.containsKey(0x028E98), isFalse);
      });
    });

    test('readEmbroideryFile downloads main data', () async {
      setSewingMode();
      putBytes(0x024080, [1]); // file count
      putBytes(0x028F40, [0, 0, 0, 4, 0, 0, 0, 0]); // data len 4, extra 0
      putBytes(0x028F48, [0xAA, 0xBB, 0xCC, 0xDD]);

      final file = await controller.readEmbroideryFile(
          StorageLocation.embroideryModuleMemory, 0);

      expect(file, isNotNull);
      expect(file!.fileData, [0xAA, 0xBB, 0xCC, 0xDD]);
      expect(file.fileExtraData, isNull);
    });

    test('readEmbroideryFile decrypts the extra-data block on fw >= 3.09',
        () async {
      setSewingMode();
      putStr(0x200100, 'NMMV04.00'); // v4 -> hasExtraDataBlock
      putBytes(0x024080, [1]); // file count
      final exp = [0xAA, 0xBB, 0x80, 0x81];
      final extraPayload = [1, 2, 3, 4];
      final wireExtra = DesignCipher.frameAndEncrypt(extraPayload);
      putBytes(0x028F40,
          [0, 0, 0, exp.length, 0, 0, 0, wireExtra.length]); // data + extra len
      putBytes(0x028F48, [...exp, ...wireExtra]);

      final file = await controller.readEmbroideryFile(
          StorageLocation.embroideryModuleMemory, 0);

      expect(file, isNotNull);
      expect(file!.fileData, exp);
      expect(file.fileExtraData, extraPayload);
    });

    test('readEmbroideryFile omits the extra-data block on a v2 module',
        () async {
      // A pre-2.10 (v2) module takes the legacy subset path: it has no
      // extra-data-block concept, so any reported trailer is not attached
      // (SerialProtocol/DllAnalysis.md ┬º5.2, Gate A).
      setSewingMode();
      putStr(0x200100, 'NMMV02.08'); // v2 -> legacy subset path
      putBytes(0x024080, [1]); // file count
      final exp = [0xAA, 0xBB, 0x80, 0x81];
      putBytes(0x028F40, [0, 0, 0, exp.length, 0, 0, 0, 4]); // data + extra len
      putBytes(0x028F48, [...exp, 0x11, 0x22, 0x33, 0x44]);

      final file = await controller.readEmbroideryFile(
          StorageLocation.embroideryModuleMemory, 0);

      expect(file, isNotNull);
      expect(file!.fileData, exp);
      expect(file.fileExtraData, isNull);
    });

    test('writeEmbroideryFile omits the extra-data block on a v2 module',
        () async {
      // v2 cannot store the extra-data trailer, so the extra-length field stays
      // zero and no trailer bytes are written even when the file carries some.
      setSewingMode();
      putStr(0x200100, 'NMMV02.08'); // v2 -> legacy subset path
      final file = EmbroideryFile(
        fileName: 'D',
        fileData: Uint8List.fromList([0xAA, 0xBB, 0x80, 0x81]),
        fileExtraData: Uint8List.fromList([1, 2, 3, 4]),
        previewImageData: Uint8List(558),
      );
      final expected = controller.createMainDataBlock(file, extraOverride: const []);

      final result = await controller.writeEmbroideryFile(
          file, StorageLocation.embroideryModuleMemory);
      expect(result.success, isTrue);
      expect(expected.sublist(172, 176), [0, 0, 0, 0]); // extra length = 0
      for (var i = 0; i < expected.length; i++) {
        expect(machine.memory[0x028E98 + i], expected[i], reason: 'main[$i]');
      }
    });

    test('writeEmbroideryFile frames + encrypts extra data on fw >= 3.09',
        () async {
      setSewingMode();
      putStr(0x200100, 'NMMV04.00'); // v4 -> hasExtraDataBlock
      final extraPayload = Uint8List.fromList([1, 2, 3, 4]);
      final file = EmbroideryFile(
        fileName: 'D',
        fileData: Uint8List.fromList([0xAA, 0xBB, 0x80, 0x81]),
        fileExtraData: extraPayload,
        previewImageData: Uint8List(558),
      );
      final wireExtra = DesignCipher.frameAndEncrypt(extraPayload);
      final expected =
          controller.createMainDataBlock(file, extraOverride: wireExtra);

      final result = await controller.writeEmbroideryFile(
          file, StorageLocation.embroideryModuleMemory);
      expect(result.success, isTrue);
      for (var i = 0; i < expected.length; i++) {
        expect(machine.memory[0x028E98 + i], expected[i], reason: 'main[$i]');
      }
    });

    test('deleteEmbroideryFile completes', () async {
      setSewingMode();
      final ok = await controller.deleteEmbroideryFile(
          StorageLocation.embroideryModuleMemory, 5);
      expect(ok, isTrue);
    });

    test('writeEmbroideryFile uploads main and preview blocks', () async {
      setSewingMode();
      final file = EmbroideryFile(
        fileName: 'MyDesign',
        fileData: Uint8List.fromList(List.generate(20, (i) => i & 0xFF)),
        previewImageData: Uint8List.fromList(List.generate(558, (i) => i & 0xFF)),
      );

      final mainBlock = controller.createMainDataBlock(file);
      final previewBlock = controller.createPreviewDataBlock(file);

      final result = await controller.writeEmbroideryFile(
          file, StorageLocation.embroideryModuleMemory);
      expect(result.success, isTrue);

      for (var i = 0; i < mainBlock.length; i++) {
        expect(machine.memory[0x028E98 + i], mainBlock[i], reason: 'main[$i]');
      }
      for (var i = 0; i < previewBlock.length; i++) {
        expect(machine.memory[0x024480 + i], previewBlock[i],
            reason: 'preview[$i]');
      }
      expect(machine.memory[0x0240B9], 0xA4);
      expect(machine.memory[0x02409D], 0x01);
      // Filename written at 0x0240D5.
      expect(machine.memory[0x0240D5], 'M'.codeUnitAt(0));
    });

    test('a second operation is rejected while busy is not applicable here',
        () async {
      // Sequential operations should each succeed.
      setSewingMode();
      putBytes(0x024080, [0]); // zero files
      final files = await controller
          .readEmbroideryFiles(StorageLocation.embroideryModuleMemory);
      expect(files, isNotNull);
      expect(files, isEmpty);
    });
  });
}

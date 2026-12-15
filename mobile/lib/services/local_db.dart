import 'dart:convert';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../models/exam_bundle.dart';

/// Offline-First SQLite Database on the Mobile Device (FR-09, FR-15, Fig 3.7).
/// Stores downloaded exam bundles (answer keys + students) and pending graded sheets.
class LocalDb {
  LocalDb._();
  static final LocalDb instance = LocalDb._();

  Database? _db;

  Future<Database> get database async {
    if (_db != null) return _db!;
    final dbPath = p.join(await getDatabasesPath(), 'seas_offline.db');
    _db = await openDatabase(
      dbPath,
      version: 1,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE exam_bundles (
            exam_id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            subject_name TEXT NOT NULL,
            academic_unit_name TEXT NOT NULL,
            bundle_json TEXT NOT NULL,
            downloaded_at TEXT NOT NULL
          )
        ''');

        await db.execute('''
          CREATE TABLE graded_sheets (
            qr_payload TEXT PRIMARY KEY,
            exam_id TEXT NOT NULL,
            student_code TEXT NOT NULL,
            student_name TEXT NOT NULL,
            version_code TEXT NOT NULL,
            total_score REAL NOT NULL,
            total_marks REAL NOT NULL,
            correct_cnt INTEGER NOT NULL,
            wrong_cnt INTEGER NOT NULL,
            blank_cnt INTEGER NOT NULL,
            double_mark_cnt INTEGER NOT NULL,
            requires_review INTEGER NOT NULL,
            sync_status TEXT NOT NULL DEFAULT 'PENDING',
            answers_json TEXT NOT NULL,
            scanned_at TEXT NOT NULL
          )
        ''');
      },
    );
    return _db!;
  }

  Future<void> saveExamBundle(Map<String, dynamic> rawBundle) async {
    final db = await database;
    await db.insert(
      'exam_bundles',
      {
        'exam_id': rawBundle['exam_id'],
        'title': rawBundle['title'],
        'subject_name': rawBundle['subject_name'] ?? '',
        'academic_unit_name': rawBundle['academic_unit_name'] ?? '',
        'bundle_json': jsonEncode(rawBundle),
        'downloaded_at': DateTime.now().toUtc().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<OfflineExamBundle>> listCachedBundles() async {
    final db = await database;
    final rows = await db.query('exam_bundles', orderBy: 'downloaded_at DESC');
    return rows
        .map((r) => OfflineExamBundle.fromJson(jsonDecode(r['bundle_json'] as String) as Map<String, dynamic>))
        .toList();
  }

  Future<OfflineExamBundle?> getBundle(String examId) async {
    final db = await database;
    final rows = await db.query('exam_bundles', where: 'exam_id = ?', whereArgs: [examId]);
    if (rows.isEmpty) return null;
    return OfflineExamBundle.fromJson(jsonDecode(rows.first['bundle_json'] as String) as Map<String, dynamic>);
  }

  Future<void> saveGradedSheetLocally(LocalGradedSheet sheet) async {
    final db = await database;
    await db.insert(
      'graded_sheets',
      {
        'qr_payload': sheet.qrPayload,
        'exam_id': sheet.examId,
        'student_code': sheet.studentCode,
        'student_name': sheet.studentName,
        'version_code': sheet.versionCode,
        'total_score': sheet.totalScore,
        'total_marks': sheet.totalMarks,
        'correct_cnt': sheet.correctCnt,
        'wrong_cnt': sheet.wrongCnt,
        'blank_cnt': sheet.blankCnt,
        'double_mark_cnt': sheet.doubleMarkCnt,
        'requires_review': sheet.requiresReview ? 1 : 0,
        'sync_status': 'PENDING',
        'answers_json': sheet.encodeAnswersJson(),
        'scanned_at': sheet.scannedAt.toUtc().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<Map<String, dynamic>>> getPendingSheets() async {
    final db = await database;
    return db.query('graded_sheets', where: "sync_status = 'PENDING'");
  }

  Future<int> countPendingSync() async {
    final db = await database;
    final res = await db.rawQuery("SELECT COUNT(*) AS cnt FROM graded_sheets WHERE sync_status = 'PENDING'");
    return Sqflite.firstIntValue(res) ?? 0;
  }

  Future<void> markSynced(List<String> qrPayloads) async {
    if (qrPayloads.isEmpty) return;
    final db = await database;
    final batch = db.batch();
    for (final qr in qrPayloads) {
      batch.update('graded_sheets', {'sync_status': 'SYNCED'}, where: 'qr_payload = ?', whereArgs: [qr]);
    }
    await batch.commit(noResult: true);
  }
}

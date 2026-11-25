import 'dart:io';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../l10n/l10n.dart';
import '../services/backup_service.dart';
import '../services/data_reset.dart';
import '../settings/app_settings.dart';
import 'modernist.dart';

/// Settings › Save a backup: the file goes to the share sheet.
Future<void> saveBackup(BuildContext context) async {
  final messenger = ScaffoldMessenger.of(context);
  final failed = context.l10n.backupSaveFailed;
  if (!await BackupService.save()) messenger.showSnackBar(toast(failed));
}

/// Settings › Restore from a backup, and the same link on the first
/// onboarding page: pick the file, say what is in it, add it, then restart
/// the screens. From onboarding that lands on Today, since the family's
/// names came with the backup.
Future<void> restoreBackup(BuildContext context) async {
  final messenger = ScaffoldMessenger.of(context);
  final l10n = context.l10n;

  String? path;
  try {
    path = await BackupService.pickFile();
  } catch (e) {
    debugPrint('[backup] picker failed: $e');
    messenger.showSnackBar(toast(l10n.backupRestoreFailed));
    return;
  }
  if (path == null) return; // cancelled

  Backup backup;
  try {
    backup = BackupService.parse(await File(path).readAsString());
  } on BackupException catch (e) {
    if (context.mounted) {
      await _tell(context, e.problem == BackupProblem.tooNew
          ? l10n.backupTooNew
          : l10n.backupNotValid);
    }
    return;
  } catch (_) {
    // Not text at all (a photo, a PDF).
    if (context.mounted) await _tell(context, l10n.backupNotValid);
    return;
  }
  if (!context.mounted) return;

  final saved = backup.savedAt;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(ctx.l10n.backupRestoreQuestion),
      content: Text(ctx.l10n.backupRestoreBody(
        saved == null
            ? '?'
            : AppSettings.instance
                .fmtDate(DateFormat('yyyy-MM-dd').format(saved)),
        backup.entries,
        backup.plans,
      )),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(ctx.l10n.cancel)),
        TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(ctx.l10n.backupRestoreAction)),
      ],
    ),
  );
  if (ok != true) return;

  try {
    await BackupService.restore(backup);
  } catch (e) {
    debugPrint('[backup] restore failed: $e');
    messenger.showSnackBar(toast(l10n.backupRestoreFailed));
    return;
  }
  appGeneration.value++; // every screen reloads with the restored log
  messenger.showSnackBar(toast(l10n.backupRestored));
}

Future<void> _tell(BuildContext context, String message) => showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        content: Text(message),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: Text(ctx.l10n.ok)),
        ],
      ),
    );

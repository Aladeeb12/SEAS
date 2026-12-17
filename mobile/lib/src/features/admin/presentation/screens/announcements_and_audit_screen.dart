import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/l10n/seas_strings.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../database/repository_providers.dart';
import '../../../academic/domain/entities/institutional_entities.dart';

/// Phase 3 **Institutional Announcements & Immutable Audit Log Viewer** Screen.
class AnnouncementsAndAuditScreen extends ConsumerStatefulWidget {
  final String institutionId;
  final String currentUserId;

  const AnnouncementsAndAuditScreen({
    super.key,
    required this.institutionId,
    required this.currentUserId,
  });

  @override
  ConsumerState<AnnouncementsAndAuditScreen> createState() => _AnnouncementsAndAuditScreenState();
}

class _AnnouncementsAndAuditScreenState extends ConsumerState<AnnouncementsAndAuditScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _openCreateAnnouncementDialog() async {
    final s = SeasStrings.of(context);
    final titleCtrl = TextEditingController();
    final bodyCtrl = TextEditingController();
    var audience = 'students_guardians';

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(s.t('نشر إعلان مؤسسي جديد', 'Publish Announcement')),
          content: SizedBox(
            width: 460,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  value: audience,
                  decoration: InputDecoration(labelText: s.t('الجمهور المستهدف', 'Audience')),
                  items: [
                    DropdownMenuItem<String>(value: 'all', child: Text(s.t('الجميع', 'All Users'))),
                    DropdownMenuItem<String>(
                      value: 'students_guardians',
                      child: Text(s.t('الطلاب وأولياء الأمور', 'Students & Guardians')),
                    ),
                    DropdownMenuItem<String>(value: 'teachers', child: Text(s.t('المعلمون فقط', 'Teachers Only'))),
                    DropdownMenuItem<String>(value: 'staff', child: Text(s.t('الكادر الإداري والتصحيح', 'Staff Only'))),
                  ],
                  onChanged: (v) {
                    if (v != null) setDialogState(() => audience = v);
                  },
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: titleCtrl,
                  decoration: InputDecoration(labelText: s.t('عنوان الإعلان *', 'Title *')),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: bodyCtrl,
                  maxLines: 4,
                  decoration: InputDecoration(labelText: s.t('نص الإعلان *', 'Body *')),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
            FilledButton(
              onPressed: () async {
                if (titleCtrl.text.trim().isEmpty || bodyCtrl.text.trim().isEmpty) return;
                await ref.read(institutionalRepositoryProvider).publishAnnouncement(
                      institutionId: widget.institutionId,
                      audience: audience,
                      title: titleCtrl.text.trim(),
                      body: bodyCtrl.text.trim(),
                      createdBy: widget.currentUserId,
                    );
                if (ctx.mounted) Navigator.of(ctx).pop();
              },
              child: Text(s.t('نشر الإعلان', 'Publish')),
            ),
          ],
        ),
      ),
    );

    titleCtrl.dispose();
    bodyCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = SeasStrings.of(context);
    final tokens = SeasTheme.tokensOf(context);
    final instRepo = ref.watch(institutionalRepositoryProvider);

    return Column(
      children: [
        Material(
          color: tokens.cardSurface,
          child: TabBar(
            controller: _tabController,
            tabs: [
              Tab(
                icon: const Icon(Icons.campaign_outlined),
                text: s.t('الإعلانات المؤسسية', 'Announcements'),
              ),
              Tab(
                icon: const Icon(Icons.history_edu_outlined),
                text: s.t('سجل التدقيق غير القابل للتعديل', 'Immutable Audit Log'),
              ),
            ],
          ),
        ),
        Expanded(
          child: TabBarView(
            controller: _tabController,
            children: [
              StreamBuilder<List<AnnouncementEntity>>(
                stream: instRepo.watchAnnouncements(widget.institutionId),
                builder: (context, snap) {
                  final items = snap.data ?? const <AnnouncementEntity>[];
                  return ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      Wrap(
                        spacing: 10,
                        runSpacing: 8,
                        alignment: WrapAlignment.spaceBetween,
                        children: [
                          Text(
                            s.t('الإعلانات (${items.length})', 'Announcements (${items.length})'),
                            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                          ),
                          FilledButton.icon(
                            onPressed: () => unawaited(_openCreateAnnouncementDialog()),
                            icon: const Icon(Icons.add_alert_outlined),
                            label: Text(s.t('إعلان جديد', 'New Announcement')),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      if (items.isEmpty)
                        Card(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Center(
                              child: Text(s.t('لا توجد إعلانات منشورة بعد.', 'No announcements published yet.')),
                            ),
                          ),
                        )
                      else
                        for (final a in items)
                          Card(
                            margin: const EdgeInsets.only(bottom: 8),
                            child: ListTile(
                              leading: CircleAvatar(
                                backgroundColor: tokens.tealAccent.withAlpha(35),
                                foregroundColor: tokens.primaryNavy,
                                child: const Icon(Icons.campaign_outlined),
                              ),
                              title: Text(a.title, style: const TextStyle(fontWeight: FontWeight.bold)),
                              subtitle: Text('${a.body}\n${a.audience} • ${a.publishedAtUtc.toIso8601String().substring(0, 16)}'),
                              isThreeLine: true,
                            ),
                          ),
                    ],
                  );
                },
              ),
              StreamBuilder<List<AuditLogEntity>>(
                stream: instRepo.watchAuditLogs(widget.institutionId),
                builder: (context, snap) {
                  final logs = snap.data ?? const <AuditLogEntity>[];
                  if (logs.isEmpty) {
                    return Center(
                      child: Text(
                        s.t('لا توجد عمليات مسجلة في سجل التدقيق بعد.', 'No audit entries recorded yet.'),
                        style: TextStyle(color: tokens.textSecondary),
                      ),
                    );
                  }
                  return ListView.separated(
                    padding: const EdgeInsets.all(16),
                    itemCount: logs.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 6),
                    itemBuilder: (context, idx) {
                      final log = logs[idx];
                      return Card(
                        child: ListTile(
                          leading: Icon(Icons.verified_user_outlined, color: tokens.primaryNavy),
                          title: Text(
                            '${log.action} (${log.entityType})',
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
                          ),
                          subtitle: Text(
                            'Role: ${log.actorRole} • ${log.createdAtUtc.toIso8601String()}'
                            '${log.reason != null ? "\n${log.reason}" : ""}',
                            style: TextStyle(fontSize: 11.5, color: tokens.textSecondary),
                          ),
                        ),
                      );
                    },
                  );
                },
              ),
            ],
          ),
        ),
      ],
    );
  }
}

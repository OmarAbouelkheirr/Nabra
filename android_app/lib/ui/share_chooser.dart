import 'package:material_ui/material_ui.dart';

import '../history/history_view.dart';
import '../share/shared_media.dart';

Future<SharedFile?> showSharedFileChooser(BuildContext context, List<SharedFile> files) {
  return showModalBottomSheet<SharedFile>(
    context: context,
    showDragHandle: true,
    builder: (context) {
      final scheme = Theme.of(context).colorScheme;
      final text = Theme.of(context).textTheme;
      final maxHeight = MediaQuery.sizeOf(context).height * 0.55;
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'اختر ملفًا للتعرّف',
                style: text.titleLarge?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              Text(
                'يمكن معالجة ملف واحد في كل مرة.',
                style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: maxHeight),
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: files.length,
                  separatorBuilder: (_, _) => const Divider(indent: 16, endIndent: 16),
                  itemBuilder: (context, index) {
                    final file = files[index];
                    final supported = shareFileSupported(file);
                    final name = file.displayName ?? 'ملف بدون اسم';
                    final video = file.kind == SharedMediaKind.video;
                    return ListTile(
                      enabled: supported,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                      leading: Icon(
                        video ? Icons.movie_outlined : Icons.audio_file_rounded,
                        color: supported ? scheme.primary : scheme.onSurfaceVariant,
                      ),
                      title: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textDirection: fileNameTextDirection(name),
                      ),
                      subtitle: Text(supported ? (video ? 'فيديو' : 'صوت') : 'غير مدعوم'),
                      onTap: supported ? () => Navigator.of(context).pop(file) : null,
                    );
                  },
                ),
              ),
              const SizedBox(height: 4),
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('إلغاء'),
              ),
            ],
          ),
        ),
      );
    },
  );
}

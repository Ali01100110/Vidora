import 'package:flutter/material.dart';

import '../l10n.dart';
import '../photo_extractor.dart';

/// Tick the pictures of a post, then download them.
class PhotoChooser extends StatelessWidget {
  const PhotoChooser({
    super.key,
    required this.photos,
    required this.selected,
    required this.onToggle,
    required this.onDownload,
  });

  final List<PhotoItem> photos;
  final Set<int> selected;
  final void Function(int) onToggle;
  final VoidCallback onDownload;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FilledButton.icon(
          onPressed: selected.isEmpty ? null : onDownload,
          icon: const Icon(Icons.download),
          label: Text('${t('download')} (${selected.length})'),
        ),
        if (photos.length > 1) const SizedBox(height: 8),
        if (photos.length > 1)
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: photos.length,
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: photos.length == 1 ? 1 : 3,
              mainAxisSpacing: 6,
              crossAxisSpacing: 6,
            ),
            itemBuilder: (context, i) => GestureDetector(
              onTap: () => onToggle(i),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ColoredBox(color: scheme.surfaceContainerHighest),
                    if (photos[i].thumbnail != null)
                      Image.network(
                        photos[i].thumbnail!,
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => const Icon(Icons.image),
                      ),
                    if (photos[i].isVideo)
                      const Icon(
                        Icons.play_circle_fill,
                        color: Colors.white70,
                        size: 36,
                      ),
                    PositionedDirectional(
                      top: 4,
                      end: 4,
                      child: Icon(
                        selected.contains(i)
                            ? Icons.check_circle
                            : Icons.circle_outlined,
                        color: selected.contains(i)
                            ? scheme.primary
                            : Colors.white,
                        shadows: const [Shadow(blurRadius: 6)],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

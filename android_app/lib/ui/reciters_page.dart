import 'package:material_ui/material_ui.dart';

class RecitersPage extends StatefulWidget {
  const RecitersPage({super.key, required this.names});

  final List<String> names;

  @override
  State<RecitersPage> createState() => _RecitersPageState();
}

class _RecitersPageState extends State<RecitersPage> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final query = _query.trim();
    final visible = widget.names.where((name) => query.isEmpty || name.contains(query)).toList();
    return Scaffold(
      appBar: AppBar(title: Text('القرّاء المعروفون (${widget.names.length})')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: TextField(
              textInputAction: TextInputAction.search,
              decoration: const InputDecoration(
                hintText: 'ابحث عن قارئ',
                prefixIcon: Icon(Icons.search),
                border: OutlineInputBorder(),
              ),
              onChanged: (value) => setState(() => _query = value),
            ),
          ),
          Expanded(
            child: visible.isEmpty
                ? const Center(child: Text('لا يوجد قارئ بهذا الاسم.'))
                : ListView.separated(
                    itemCount: visible.length,
                    separatorBuilder: (context, index) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      return ListTile(
                        minVerticalPadding: 14,
                        title: Text(visible[index]),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

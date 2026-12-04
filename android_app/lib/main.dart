import 'package:material_ui/material_ui.dart';

import 'theme.dart';
import 'ui/home_page.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const MinQariApp());
}

class MinQariApp extends StatelessWidget {
  const MinQariApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'نَبرة',
      debugShowCheckedModeBanner: false,
      locale: const Locale('ar'),
      supportedLocales: const [Locale('ar')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: buildAppTheme(Brightness.light),
      darkTheme: buildAppTheme(Brightness.dark),
      home: const HomePage(),
    );
  }
}

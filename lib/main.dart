import 'package:flutter/widgets.dart';

import 'app.dart';

export 'app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final app = await createMobileApp();
  runApp(app);
}

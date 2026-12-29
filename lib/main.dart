import 'package:flutter/material.dart';

import 'services/hub_controller.dart';
import 'ui/app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final hub = HubController();
  await hub.init();
  runApp(HubApp(controller: hub));
}

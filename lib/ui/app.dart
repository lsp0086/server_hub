import 'package:flutter/material.dart';

import '../services/hub_controller.dart';
import 'hub/home_page.dart';
import 'theme.dart';

class HubApp extends StatelessWidget {
  const HubApp({super.key, required this.controller});

  final HubController controller;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'server_hub',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.build(),
      home: HubHomePage(controller: controller),
    );
  }
}

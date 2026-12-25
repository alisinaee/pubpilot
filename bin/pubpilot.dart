import 'dart:io';

import 'package:pubpilot/pubpilot.dart';

Future<void> main(List<String> args) async {
  exitCode = await PubpilotCli().run(args);
}

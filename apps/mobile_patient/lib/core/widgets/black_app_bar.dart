// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';

import '../theme/tokens.dart';

/// The bar of the black photo and document viewers: a white title (the app's
/// own title style is dark) and white clock and battery icons.
AppBar blackAppBar({required String title, Widget? leading}) => AppBar(
      backgroundColor: Colors.black,
      foregroundColor: Colors.white,
      systemOverlayStyle: patientOverlayStyle(onBlack: true),
      title: Text(title, style: const TextStyle(color: Colors.white)),
      leading: leading,
    );

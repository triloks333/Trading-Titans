import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../core/theme.dart';
import '../screens/main/convert_account_screen.dart';
import '../screens/main/photo_crop_screen.dart';
import '../services/auth_service.dart';
import '../services/avatar_store.dart';
import '../services/churn_telemetry_service.dart';
import '../services/profile_photo_service.dart';

enum _Choice { gallery, camera, remove }

/// "Choose from gallery / Take a photo / Remove", then positions and saves it.
/// A guest is taken to create an account first, because guests can't have a photo.
Future<void> showProfilePhotoSheet(BuildContext context) async {
  ChurnTelemetryService.instance.recordButtonTap('profile_photo_edit');
  final auth = context.read<AuthService>();
  final messenger = ScaffoldMessenger.of(context);
  if (auth.isGuest) {
    messenger.showSnackBar(const SnackBar(content: Text('Create a free account to add a photo.')));
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ConvertAccountScreen()));
    return;
  }

  final hasPhoto = AvatarStore.instance.urlFor(auth.user?.id) != null;
  final choice = await showModalBottomSheet<_Choice>(
    context: context,
    showDragHandle: true,
    builder: (sheet) {
      Widget option(_Choice c, IconData icon, String label, {Color? color}) => ListTile(
            leading: Icon(icon, color: color ?? AppColors.ink3),
            title: Text(label, style: AppFonts.sans(size: 15, color: color ?? AppColors.ink)),
            onTap: () => Navigator.pop(sheet, c),
          );
      return SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text('Profile photo', style: AppText.cardTitle),
          Padding(
            padding: const EdgeInsets.fromLTRB(AppSpacing.xl, 4, AppSpacing.xl, AppSpacing.sm),
            child: Text('Everyone on Trading Titans can see your photo.', textAlign: TextAlign.center, style: AppText.bodySmall),
          ),
          option(_Choice.gallery, Icons.photo_library_outlined, 'Choose from gallery'),
          option(_Choice.camera, Icons.photo_camera_outlined, 'Take a photo'),
          if (hasPhoto) option(_Choice.remove, Icons.delete_outline_rounded, 'Remove photo', color: AppColors.bear),
          const SizedBox(height: AppSpacing.sm),
        ]),
      );
    },
  );
  if (choice == null || !context.mounted) return;

  if (choice == _Choice.remove) {
    final problem = await ProfilePhotoService.remove();
    messenger.showSnackBar(SnackBar(content: Text(problem ?? 'Photo removed.')));
    return;
  }

  final XFile? picked;
  try {
    picked = await ImagePicker().pickImage(
      source: choice == _Choice.camera ? ImageSource.camera : ImageSource.gallery,
      preferredCameraDevice: CameraDevice.front,
      // Plenty for a 512 px photo with room to zoom, and it keeps memory use low.
      maxWidth: 1600,
      maxHeight: 1600,
    );
  } on PlatformException catch (e) {
    debugPrint('Profile photo picker failed: $e');
    messenger.showSnackBar(SnackBar(
        content: Text(choice == _Choice.camera
            ? "The camera couldn't be opened. Check that Trading Titans is allowed to use it."
            : "Your photos couldn't be opened. Check that Trading Titans is allowed to see them.")));
    return;
  }
  if (picked == null) return;
  final bytes = await picked.readAsBytes();
  if (!context.mounted) return;
  final jpeg = await Navigator.of(context).push<Uint8List>(MaterialPageRoute(builder: (_) => PhotoCropScreen(bytes: bytes)));
  if (jpeg == null) return;
  messenger.showSnackBar(const SnackBar(content: Text('Saving your photo…'), duration: Duration(seconds: 30)));
  final problem = await ProfilePhotoService.save(jpeg);
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(problem ?? 'Your new photo is live.')));
}

/// Pure Dart client for Soliplex backend HTTP and AG-UI APIs.
library soliplex_client;

// AG-UI protocol from ag_ui package.
// TextPart and ImagePart name the domain's message parts, and FileSource the
// room module's file origin; AG-UI's types of the same names are exported as
// AguiTextPart, AguiImagePart and AguiFileSource.
export 'package:ag_ui/ag_ui.dart'
    hide CancelToken, FileSource, ImagePart, TextPart;

export 'src/api/api.dart';
export 'src/application/application.dart';
export 'src/auth/auth.dart';
export 'src/domain/domain.dart';
export 'src/errors/errors.dart';
export 'src/http/http.dart';
export 'src/utils/utils.dart';

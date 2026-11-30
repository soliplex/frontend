/// A2UI surfaces shaped as the Soliplex backend sends them.
library;

const String basicCatalogId =
    'https://a2ui.org/specification/v1_0/catalogs/basic/catalog.json';

const String nameFormMessageId = 'a2ui-surface-call_1';

/// The backend's `a2ui_name_form` example: a card asking for a name, whose
/// button sends it back as `context.name`.
Map<String, dynamic> nameFormContent({
  String surfaceId = 'name_form_call_1',
  String prompt = 'What should I call you?',
}) {
  Map<String, dynamic> op(String kind, Map<String, dynamic> body) => {
        'version': '1.0',
        kind: {'surfaceId': surfaceId, ...body},
      };

  return {
    'a2ui_operations': [
      op('createSurface', {'catalogId': basicCatalogId}),
      op('updateComponents', {
        'components': [
          {'id': 'root', 'component': 'Card', 'child': 'form'},
          {
            'id': 'form',
            'component': 'Column',
            'children': ['prompt', 'name_field', 'submit'],
          },
          {'id': 'prompt', 'component': 'Text', 'text': prompt},
          {
            'id': 'name_field',
            'component': 'TextField',
            'label': 'Name',
            'value': {'@path': '/name'},
          },
          {
            'id': 'submit',
            'component': 'Button',
            'child': 'submit_label',
            'variant': 'primary',
            'action': {
              'event': {
                'name': 'submit_name',
                'context': {
                  'name': {'@path': '/name'},
                },
              },
            },
          },
          {'id': 'submit_label', 'component': 'Text', 'text': 'Submit'},
        ],
      }),
      op('updateDataModel', {
        'path': '/',
        'value': {'name': ''},
      }),
    ],
  };
}

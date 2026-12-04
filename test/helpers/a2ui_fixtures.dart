/// The backend's `a2ui_name_form`: a name field and a Submit button that
/// sends it back as `context.name`.
Map<String, dynamic> nameFormContent({
  String prompt = 'What should I call you?',
}) {
  Map<String, dynamic> op(String kind, Map<String, dynamic> body) => {
        'version': '1.0',
        kind: {'surfaceId': 'name_form_call_1', ...body},
      };
  return {
    'a2ui_operations': [
      op('createSurface', {
        'catalogId':
            'https://a2ui.org/specification/v1_0/catalogs/basic/catalog.json',
      }),
      op('updateComponents', {
        'components': [
          {'id': 'root', 'component': 'Card', 'child': 'form'},
          {
            'id': 'form',
            'component': 'Column',
            'children': ['prompt', 'field', 'submit'],
          },
          {'id': 'prompt', 'component': 'Text', 'text': prompt},
          {
            'id': 'field',
            'component': 'TextField',
            'label': 'Name',
            'value': {'@path': '/name'},
          },
          {
            'id': 'submit',
            'component': 'Button',
            'child': 'submit_label',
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

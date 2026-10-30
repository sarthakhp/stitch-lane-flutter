const String defaultAiChatModel = 'gemini-3.5-flash-lite';
const String defaultAiFormattingModel = 'gemini-2.5-flash-lite';
const String defaultSttModel = 'gemini:gemini-3.5-flash-lite';

/// The chat's system prompt and tools now live in `genie/` (GeniePrompt,
/// GenieSkills); this is only the shape of the model's JSON reply.
const aiResponseSchema = {
  'type': 'object',
  'properties': {
    'response_text': {
      'type': 'string',
      'description': 'Markdown formatted response to the user',
    },
    'ui_components': {
      'type': 'array',
      'items': {
        'type': 'object',
        'properties': {
          'type': {
            'type': 'string',
            'enum': ['customer', 'order'],
          },
          'id': {
            'type': 'string',
            'description': 'The database UUID of the customer or order',
          },
        },
        'required': ['type', 'id'],
      },
    },
    'heard': {
      'type': 'string',
      'description':
          'Only when a voice clip is attached: what she actually said, '
          'written out in her own language. Empty otherwise.',
    },
    'quick_replies': {
      'type': 'array',
      'items': {'type': 'string'},
      'description':
          'Up to 3 short tappable answers when you ask her a question or she '
          'must choose (names, yes/no, dates). Empty otherwise.',
    },
  },
  'required': ['response_text', 'ui_components'],
};

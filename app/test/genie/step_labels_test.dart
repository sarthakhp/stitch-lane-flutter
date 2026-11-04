import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/domain/services/genie/genie_step_labels.dart';

void main() {
  test('says what is happening, then what happened', () {
    expect(GenieStepLabels.running('find_customers', {'nameLike': 'meena'}),
        'Looking up customer "meena"');
    expect(GenieStepLabels.done('find_customers', {'nameLike': 'meena'}),
        'Looked up customer "meena"');
    expect(GenieStepLabels.done('propose_set_price', {'value': 2000}),
        'Prepared a price change to ₹2000');
  });

  test('a tool it does not know is shown by its own name, never blank', () {
    expect(GenieStepLabels.done('brand_new_tool', const {}), 'brand_new_tool');
  });

  test('missing arguments do not break a label', () {
    expect(GenieStepLabels.running('find_customers', const {}), 'Looking up customer');
    expect(GenieStepLabels.done('propose_record_payment', const {}), 'Prepared a payment');
  });
}

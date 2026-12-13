import 'package:flutter_test/flutter_test.dart';
import 'package:video_editor/model/folder_tree.dart';

void main() {
  test('folders become a tree, level by level', () {
    final root = FolderNode.build([
      {
        'id': '1',
        'name': 'Camera',
        'path': 'DCIM/Camera/',
        'count': 5,
        'cover': 'c1',
      },
      {
        'id': '2',
        'name': 'Download',
        'path': 'Download/',
        'count': 2,
        'cover': 'c2',
      },
      {
        'id': '3',
        'name': 'Trips',
        'path': 'DCIM/Camera/Trips/',
        'count': 1,
        'cover': 'c3',
      },
      {
        'id': '4',
        'name': 'Camera',
        'path': 'DCIM/Camera/',
        'count': 1,
        'cover': 'c4',
      },
    ]);
    expect(root.children.map((c) => c.name), ['DCIM', 'Download']);
    final camera = root.find('DCIM/Camera')!;
    expect(camera.ids, ['1', '4']);
    expect(camera.ownCount, 6);
    expect(camera.totalCount, 7);
    expect(root.find('DCIM')!.totalCount, 7);
    expect(root.find('DCIM')!.ids, isEmpty);
    expect(root.chain('DCIM/Camera/Trips').map((n) => n.name), [
      '',
      'DCIM',
      'Camera',
      'Trips',
    ]);
    // A folder that's gone: as far down as it still exists.
    expect(root.chain('DCIM/Old').map((n) => n.name), ['', 'DCIM']);
  });
}

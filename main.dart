import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';

const api = 'https://api.audius.co/v1';
const appName = 'MyMusic';

final player = AudioPlayer();
final store = Store();
List<Track> queue = [];

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await store.load();
  runApp(MaterialApp(
    title: appName,
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      colorScheme: const ColorScheme.dark(primary: Colors.white, surface: Colors.black),
    ),
    home: const Home(),
  ));
}

class Track {
  final String id, title, artist;
  final bool canDownload;
  Track(this.id, this.title, this.artist, this.canDownload);
  factory Track.api(Map j) => Track(j['id'], j['title'], j['user']['name'],
      j['is_downloadable'] == true && j['is_download_gated'] != true);
  factory Track.saved(Map j) => Track(j['id'], j['title'], j['artist'], j['dl']);
  Map toJson() => {'id': id, 'title': title, 'artist': artist, 'dl': canDownload};
}

class Store extends ChangeNotifier {
  late Directory dir;
  Map<String, List<Track>> playlists = {};
  Map<String, Track> downloads = {};

  File get db => File('${dir.path}/library.json');
  File audio(String id) => File('${dir.path}/$id.mp3');

  Future<void> load() async {
    dir = await getApplicationDocumentsDirectory();
    if (!await db.exists()) return;
    final j = jsonDecode(await db.readAsString());
    (j['playlists'] as Map).forEach((name, list) {
      playlists[name] = [for (final t in list) Track.saved(t)];
    });
    for (final t in j['downloads']) {
      downloads[t['id']] = Track.saved(t);
    }
  }

  Future<void> save() async {
    notifyListeners();
    await db.writeAsString(jsonEncode(
        {'playlists': playlists, 'downloads': downloads.values.toList()}));
  }

  void add(String name, Track t) {
    final list = playlists.putIfAbsent(name, () => []);
    if (!list.any((x) => x.id == t.id)) list.add(t);
    save();
  }

  Future<String> download(Track t) async {
    try {
      final r = await http.get(Uri.parse('$api/tracks/${t.id}/download?app_name=$appName'));
      if (r.statusCode != 200) return 'Download failed (${r.statusCode})';
      await audio(t.id).writeAsBytes(r.bodyBytes);
      downloads[t.id] = t;
      await save();
      return 'Downloaded ${t.title}';
    } catch (_) {
      return 'Download failed. Check your internet.';
    }
  }
}

Future<void> play(List<Track> list, int i) async {
  queue = List.of(list);
  await player.setAudioSources([
    for (final t in queue)
      store.downloads.containsKey(t.id)
          ? AudioSource.file(store.audio(t.id).path)
          : AudioSource.uri(Uri.parse('$api/tracks/${t.id}/stream?app_name=$appName'))
  ], initialIndex: i);
  player.play();
}

void toast(BuildContext c, String s) =>
    ScaffoldMessenger.of(c).showSnackBar(SnackBar(content: Text(s)));

void addSheet(BuildContext context, Track t) {
  final name = TextEditingController();
  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    builder: (c) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(c).viewInsets.bottom),
      child: ListView(shrinkWrap: true, children: [
        for (final p in store.playlists.keys)
          ListTile(
            title: Text(p),
            onTap: () {
              store.add(p, t);
              Navigator.pop(c);
            },
          ),
        Padding(
          padding: const EdgeInsets.all(16),
          child: TextField(
            controller: name,
            decoration: const InputDecoration(labelText: 'New playlist name, then press done'),
            onSubmitted: (v) {
              if (v.trim().isNotEmpty) store.add(v.trim(), t);
              Navigator.pop(c);
            },
          ),
        ),
      ]),
    ),
  );
}

class Tracks extends StatelessWidget {
  final List<Track> list;
  final String? playlist;
  const Tracks(this.list, {super.key, this.playlist});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: store,
        builder: (context, _) => ListView.builder(
          itemCount: list.length,
          itemBuilder: (context, i) {
            final t = list[i];
            final saved = store.downloads.containsKey(t.id);
            return ListTile(
              title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(saved ? '${t.artist} (offline)' : t.artist),
              onTap: () => play(list, i).catchError((_) {
                if (context.mounted) toast(context, 'Could not play this list');
              }),
              trailing: PopupMenuButton<String>(
                onSelected: (v) async {
                  if (v == 'add') addSheet(context, t);
                  if (v == 'remove') {
                    store.playlists[playlist]!.removeWhere((x) => x.id == t.id);
                    store.save();
                  }
                  if (v == 'download') {
                    toast(context, 'Downloading...');
                    final msg = await store.download(t);
                    if (context.mounted) toast(context, msg);
                  }
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(value: 'add', child: Text('Add to playlist')),
                  if (t.canDownload && !saved)
                    const PopupMenuItem(value: 'download', child: Text('Download')),
                  if (playlist != null)
                    const PopupMenuItem(value: 'remove', child: Text('Remove from playlist')),
                ],
              ),
            );
          },
        ),
      );
}

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  int tab = 0;
  List<Track> results = [];
  String status = 'Loading...';

  @override
  void initState() {
    super.initState();
    search('');
  }

  Future<void> search(String q) async {
    setState(() => status = 'Loading...');
    try {
      final path = q.isEmpty ? 'tracks/trending?' : 'tracks/search?query=${Uri.encodeQueryComponent(q)}&';
      final r = await http.get(Uri.parse('$api/${path}app_name=$appName'));
      final data = jsonDecode(r.body)['data'] as List;
      results = [for (final j in data) Track.api(j)];
      status = results.isEmpty ? 'No songs found. Try another name.' : '';
    } catch (_) {
      results = [];
      status = 'No connection. Your downloads are in Library.';
    }
    if (mounted) setState(() {});
  }

  Widget library() => ListenableBuilder(
        listenable: store,
        builder: (context, _) => ListView(children: [
          for (final e in [
            MapEntry('Downloads', store.downloads.values.toList()),
            ...store.playlists.entries
          ])
            ListTile(
              title: Text(e.key),
              subtitle: Text('${e.value.length} songs'),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => Scaffold(
                    appBar: AppBar(title: Text(e.key)),
                    body: Tracks(e.value,
                        playlist: store.playlists[e.key] == e.value ? e.key : null),
                    bottomNavigationBar: const SafeArea(child: MiniPlayer()),
                  ),
                ),
              ),
            ),
        ]),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(tab == 0 ? 'Search' : 'Library')),
        body: tab == 1
            ? library()
            : Column(children: [
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: TextField(
                    onSubmitted: search,
                    decoration: const InputDecoration(hintText: 'Song or artist'),
                  ),
                ),
                Expanded(child: status.isEmpty ? Tracks(results) : Center(child: Text(status))),
              ]),
        bottomNavigationBar: Column(mainAxisSize: MainAxisSize.min, children: [
          const MiniPlayer(),
          NavigationBar(
            selectedIndex: tab,
            onDestinationSelected: (i) => setState(() => tab = i),
            destinations: const [
              NavigationDestination(icon: Icon(Icons.search), label: 'Search'),
              NavigationDestination(icon: Icon(Icons.library_music), label: 'Library'),
            ],
          ),
        ]),
      );
}

class MiniPlayer extends StatelessWidget {
  const MiniPlayer({super.key});

  @override
  Widget build(BuildContext context) => StreamBuilder(
        stream: player.currentIndexStream,
        builder: (context, _) {
          final i = player.currentIndex;
          if (i == null || i >= queue.length) return const SizedBox.shrink();
          return ListTile(
            title: Text(queue[i].title, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(queue[i].artist),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              IconButton(icon: const Icon(Icons.skip_previous), onPressed: player.seekToPrevious),
              StreamBuilder<bool>(
                stream: player.playingStream,
                builder: (_, s) => IconButton(
                  icon: Icon(s.data == true ? Icons.pause : Icons.play_arrow),
                  onPressed: () => s.data == true ? player.pause() : player.play(),
                ),
              ),
              IconButton(icon: const Icon(Icons.skip_next), onPressed: player.seekToNext),
            ]),
          );
        },
      );
}

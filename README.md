# Magrathea

Rediscover photos from each city you’ve visited.

![San Francisco, 89% explored](Pictures/san-francisco.webp)

- **Trips** map your travels around the world.
- **Adventures** retrace your journeys across a city.
- **Fog** shows where to explore next.

Your photos never leave your Mac.

Streets you've walked light up in neon, from blue for once or twice to pink for the ones you know best. The routes are a good guess, worked out from where you took each photo.

![Every city you've visited, glowing on a map](Pictures/cities.webp)

<img src="Pictures/adventure.webp" width="49%" alt="An adventure from West Hollywood to Urban Light"> <img src="Pictures/adventure-2.webp" width="49%" alt="An adventure from Chapultepec Castle to Cuauhtémoc">
<img src="Pictures/berlin.webp" width="49%" alt="Berlin, with the streets walked there in neon"> <img src="Pictures/trips.webp" width="49%" alt="Trips, as lines from home">

## Download

[Magrathea for Mac](https://github.com/caffeinated-cocoa/magrathea/releases/latest/download/Magrathea.zip) comes with all 570 street maps, so it's about 730 MB. It needs macOS 26 and a Mac with Apple silicon.

The first time you open it, macOS says it can't check the app. Go to System Settings → Privacy & Security, scroll down and click **Open Anyway**.

## Building it

Double-click `Run.command`. The first time, it also downloads the street maps, about 700 MB. It needs macOS 26 and Xcode.

To use Xcode instead, run `zsh Tools/packs.sh get` for the maps, then open `Magrathea.xcodeproj` and run the **Magrathea** scheme. [Building Magrathea](Tools/README.md) has the rest, like adding a city.

There's an iPhone version too. It hasn't been tried on a real phone yet.

## Privacy

Magrathea only reads from Photos and never changes anything. What it learns stays on your Mac, and there's no server. Apple Maps draws the map, names the places you click and does the searching, so Apple gets those requests.

## Under the hood

- **54 million stretches of street**, in 570 cities. Each one packs down to about 13 bytes.
- **It fills in your walks.** Photos are only dots, so for each day it finds the way you probably went, with the kind of pathfinding games use. It leans toward streets and trails you already know.
- **Adventures are drawn like a subway map**, with straight runs, rounded corners and as few turns as possible. Rides are dashed, along streets you could have taken.
- **The fog is a Metal shader.** It drifts, the neon lights it from below, and streets bend a little where it crosses them.
- **It works out where you've lived**, so it knows what counts as a trip. It picks the homes that leave the fewest days away, and every move costs five days.
- **Busy streets count for more.** One with a hundred restaurants, shops and sights nearby adds ten times as much to your percentage as one with a single place.
- **Every time zone border on Earth fits in 400 KB**, so a photo's date is the date where you took it, without asking a server.
- **75,000 photos are on the map in under a second** after the first launch.
- **It started in 2007**, on Mac OS X Tiger with maps from Yahoo. The old site is in the About window.

## License

[MIT](LICENSE). The street maps are made from [OpenStreetMap](https://www.openstreetmap.org/copyright), under the [ODbL](https://opendatacommons.org/licenses/odbl/1-0/). [More about the data](Tools/README.md#city-maps).

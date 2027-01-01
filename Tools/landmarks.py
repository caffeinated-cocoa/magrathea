"""Writes App/Landmarks.json: a few landmarks for each bundled city, most iconic first, as [latitude, longitude, meters].

The app uses them to pick a photo of each city. Names are Wikipedia article titles, which supply the coordinates.
Some don't, so those have
their own after @. A number after | is how far away, in meters, people take good photos of it.
"""
import json, math, pathlib, sys, time, urllib.error, urllib.parse, urllib.request

LANDMARKS = """
Albuquerque: Old Town Albuquerque|500; Sandia Peak Tramway|3000; San Felipe de Neri Church (Albuquerque, New Mexico)@35.0969,-106.6698; KiMo Theater
Amsterdam: Rijksmuseum; Westerkerk; Magere Brug; Royal Palace of Amsterdam; Anne Frank House; De Gooyer@52.3668,4.9264
Athens: Parthenon|1500; Temple of Hephaestus@37.9756,23.7215; Temple of Olympian Zeus, Athens; Mount Lycabettus|1500; Panathenaic Stadium
Atlanta: Bank of America Plaza (Atlanta)|1500; Centennial Olympic Park; Piedmont Park|900; Georgia Aquarium; Fox Theatre (Atlanta)
Aurora: Stanley Marketplace@39.7547,-104.8774; Cherry Creek State Park|2500
Austin: Texas State Capitol|900; Congress Avenue Bridge; Zilker Park|1200; Lady Bird Lake|1500; Moody Theater
Bakersfield: Fox Theater (Bakersfield, California)@35.3760,-119.0213; Kern County Museum@35.3948,-119.0209
Baltimore: Inner Harbor|900; Fort McHenry; Washington Monument (Baltimore); Oriole Park at Camden Yards; Domino Sugar Refinery (Baltimore)@39.2745,-76.5965
Bangkok: Wat Arun|900; Grand Palace; Wat Phra Kaew; Wat Pho; King Power Mahanakhon|1200; Giant Swing
Barcelona: Sagrada Família|900; Park Güell; Casa Batlló; Casa Milà; Arc de Triomf; Barcelona Cathedral; Torre Glòries|1000
BayArea: Lake Merritt|900; Tribune Tower (Oakland); Oakland California Temple; Jack London Square; Paramount Theatre (Oakland, California); Port of Oakland@37.7955,-122.2790|1500; Cathedral of Christ the Light; Redwood Regional Park|1500; Winchester Mystery House; San Jose City Hall; Cathedral Basilica of St. Joseph (San Jose, California); Tech Interactive; Lick Observatory|1500; San Jose Museum of Art; Rosicrucian Egyptian Museum
Berlin: Brandenburg Gate; Berlin TV Tower|1500; Reichstag building; Berlin Cathedral; Berlin Victory Column; East Side Gallery@52.5050,13.4397; Oberbaum Bridge
Boston: Old North Church; Massachusetts State House; Fenway Park; Leonard P. Zakim Bunker Hill Memorial Bridge|1200; Boston Public Garden; Bunker Hill Monument; Custom House Tower; Harvard Yard
Budapest: Hungarian Parliament Building|1200; Széchenyi Chain Bridge|900; Fisherman's Bastion; Buda Castle|900; St. Stephen's Basilica; Liberty Bridge (Budapest)
CaboSanLucas: Arch of Cabo San Lucas|1500; Cabo San Lucas|900
Cancun: El Rey (archaeological site)@21.0606,-86.7815; Playa Delfines@21.0621,-86.7795; Isla Mujeres|2500; Hotel Zone (Cancún)|4000
Cartagena: Castillo San Felipe de Barajas; Cartagena Cathedral, Colombia; Walls of Cartagena@10.4265,-75.5500; Palace of Inquisition
Charleston: Rainbow Row; Arthur Ravenel Jr. Bridge|2000; St. Michael's Episcopal Church (Charleston, South Carolina); Fort Sumter; The Battery (Charleston)
Charlotte: Bank of America Corporate Center@35.2274,-80.8422|1500; Romare Bearden Park; Freedom Park (Charlotte, North Carolina); Charlotte Motor Speedway
Chicago: Cloud Gate; Willis Tower|1200; Buckingham Fountain; Navy Pier; Wrigley Building; John Hancock Center|1000; Chicago Theatre; Wrigley Field
ColoradoSprings: Garden of the Gods|1800; Pikes Peak|4000; United States Air Force Academy Cadet Chapel; The Broadmoor
Columbus: Ohio Statehouse; Ohio Stadium; LeVeque Tower|900; Scioto Mile; German Village
Copenhagen: Nyhavn; The Little Mermaid (statue); Tivoli Gardens; Christiansborg Palace@55.6761,12.5804; Church of Our Saviour, Copenhagen; Rosenborg Castle; Amalienborg
Dallas: Reunion Tower|1500; Dealey Plaza; Margaret Hunt Hill Bridge|1200; Dallas Arboretum and Botanical Garden; Bank of America Plaza (Dallas)|1000
Denver: Colorado State Capitol; Union Station (Denver); Red Rocks Amphitheatre; Denver Botanic Gardens; Coors Field; City Park (Denver)@39.7474,-104.9500|900
Detroit: Renaissance Center|1200; Ambassador Bridge|1500; Guardian Building; Michigan Central Station; Belle Isle Park (Michigan)|1800; Fox Theatre (Detroit)
Dublin: Ha'penny Bridge; Trinity College Dublin; Dublin Castle; Samuel Beckett Bridge; Christ Church Cathedral, Dublin; Spire of Dublin; Temple Bar, Dublin
Edinburgh: Edinburgh Castle|1000; Arthur's Seat|1300; Scott Monument; Calton Hill; Holyrood Palace; Royal Mile
ElPaso: Franklin Mountains State Park|5000; Plaza Theatre (El Paso); Scenic Drive (El Paso)
Florence: Florence Cathedral|1200; Ponte Vecchio; Piazzale Michelangelo; Palazzo Vecchio; Basilica of Santa Croce, Florence; Uffizi
FortWorth: Fort Worth Stockyards; Tarrant County Courthouse; Kimbell Art Museum; Fort Worth Water Gardens
Fresno: Tower Theatre (Fresno, California); Old Fresno Water Tower; Forestiere Underground Gardens
HongKong: Victoria Peak|1000; Victoria Harbour|1800; Tian Tan Buddha; Bank of China Tower (Hong Kong)|1000; Clock Tower, Hong Kong; Tsing Ma Bridge|1800; Wong Tai Sin Temple (Hong Kong)
Honolulu: Diamond Head, Hawaii|2500; Waikiki|1500; USS Arizona Memorial; Iolani Palace; Aloha Tower
Houston: Space Center Houston; JPMorgan Chase Tower (Houston)|1500; Hermann Park|900; Williams Tower|900; Rothko Chapel; San Jacinto Monument
Indianapolis: Soldiers' and Sailors' Monument (Indianapolis); Indianapolis Motor Speedway|1200; Indiana Statehouse; Indiana World War Memorial Plaza
Istanbul: Hagia Sophia; Blue Mosque, Istanbul; Galata Tower@41.0256,28.9742|800; Süleymaniye Mosque|900; Topkapı Palace; Maiden's Tower|1000; Bosphorus Bridge|1500; Dolmabahçe Palace
Jacksonville: Main Street Bridge (Jacksonville)|1000; Friendship Fountain (Jacksonville)@30.3196,-81.6597; Acosta Bridge; Jacksonville Beach, Florida|1500
KansasCity: Union Station (Kansas City, Missouri); National World War I Museum and Memorial; Country Club Plaza; Kauffman Center for the Performing Arts; Nelson-Atkins Museum of Art
KeyWest: Southernmost point buoy; Mallory Square; Ernest Hemingway House; Key West Light; Duval Street
Kyoto: Fushimi Inari-taisha|900; Kinkaku-ji; Kiyomizu-dera; Yasaka Pagoda; Arashiyama|1200; Ginkaku-ji; Tō-ji; Nijō Castle
LasVegas: Welcome to Fabulous Las Vegas sign; Bellagio (resort); Paris Las Vegas; High Roller (Ferris wheel); Luxor Las Vegas; The Strat|1200; Sphere (venue)|900; New York-New York Hotel and Casino; Caesars Palace; Fremont Street Experience
Lisbon: Belém Tower; 25 de Abril Bridge|2000; Praça do Comércio@38.7075,-9.1364; São Jorge Castle; Jerónimos Monastery; Santa Justa Lift; Padrão dos Descobrimentos; Alfama
London: Big Ben|700; Tower Bridge|800; London Eye|700; St Paul's Cathedral; Buckingham Palace; Tower of London; The Shard|900; Trafalgar Square; Westminster Abbey
LongBeach: RMS Queen Mary|1000; Aquarium of the Pacific; Villa Riviera; Lions Lighthouse
LosAngeles: Hollywood Sign|3000; Griffith Observatory|1000; Walt Disney Concert Hall; Santa Monica Pier; Venice Beach@33.9850,-118.4730|900; Getty Center; Los Angeles City Hall|700; Capitol Records Building; Urban Light; Grauman's Chinese Theatre; Watts Towers
Louisville: Churchill Downs; Big Four Bridge|900; Belle of Louisville; Muhammad Ali Center; Louisville Slugger Museum & Factory
Madrid: Royal Palace of Madrid; Metropolis Building@40.4189,-3.6974; Puerta de Alcalá; Plaza Mayor, Madrid; Cybele Palace; Temple of Debod; Parque del Buen Retiro, Madrid|900; Puerta del Sol
Memphis: Graceland; Beale Street@35.1395,-90.0520; Memphis Pyramid|1000; Hernando de Soto Bridge|1300; National Civil Rights Museum; Sun Studio
Mesa: Mesa Arizona Temple; Superstition Mountains|8000; Usery Mountain Regional Park@33.4740,-111.6130|3000
MexicoCity: Palacio de Bellas Artes; Angel of Independence; Mexico City Metropolitan Cathedral; Teotihuacan|1500; Chapultepec Castle; Monumento a la Revolución; Torre Latinoamericana|600; Zócalo; Museo Soumaya; Frida Kahlo Museum; Xochimilco@19.2630,-99.1000|1500
Miami: Freedom Tower (Miami); Vizcaya Museum and Gardens; Wynwood Walls@25.8011,-80.1993; Bayside Marketplace; Little Havana|700; Miami Marine Stadium; Pérez Art Museum Miami@25.7859,-80.1862
MiamiBeach: Ocean Drive (South Beach); South Beach|900; Art Deco Historic District (Miami Beach)@25.7807,-80.1300; Fontainebleau Miami Beach; Española Way; South Pointe Park
Milan: Milan Cathedral; Galleria Vittorio Emanuele II; Sforza Castle; Arch of Peace; Bosco Verticale; Santa Maria delle Grazie (Milan); San Siro
Milwaukee: Milwaukee Art Museum|700; Milwaukee City Hall; Hoan Bridge|1300; Pabst Mansion; North Point Light
Minneapolis: Spoonbridge and Cherry; Stone Arch Bridge (Minneapolis)|700; Gold Medal Flour@44.9787,-93.2567; Minnehaha Park (Minneapolis); IDS Center|900; Guthrie Theater
MontegoBay: Doctor's Cave Beach@18.4870,-77.9290; Rose Hall, Montego Bay; Sam Sharpe Square@18.4716,-77.9190
Montreal: Notre-Dame Basilica (Montreal); Mount Royal|1300; Saint Joseph's Oratory; Biosphere (Montreal)@45.5141,-73.5314; Olympic Stadium (Montreal)|900; Habitat 67; Jacques Cartier Bridge|1200; Old Port of Montreal
Munich: Marienplatz; Frauenkirche, Munich; Nymphenburg Palace; Siegestor; Olympiaturm|1000; Englischer Garten|1200; Oktoberfest
Nashville: Parthenon (Nashville); Ryman Auditorium; Honky Tonk Highway; AT&T Building (Nashville)|900; John Seigenthaler Pedestrian Bridge; Tennessee State Capitol; Grand Ole Opry
Nassau: Atlantis Paradise Island|900; Queen's Staircase; Fort Charlotte (Nassau); Parliament Square, Nassau@25.0779,-77.3410; Cable Beach (Nassau)@25.0763,-77.4040|900
NewOrleans: St. Louis Cathedral (New Orleans); Jackson Square (New Orleans); Bourbon Street@29.9590,-90.0650; Preservation Hall; Crescent City Connection@29.9385,-90.0570|1500; Garden District, New Orleans; New Orleans City Park|900; French Quarter
NewYork: Statue of Liberty|2000; Brooklyn Bridge|900; Empire State Building|900; Times Square; Chrysler Building|600; Flatiron Building; One World Trade Center|900; Central Park|1500; Grand Central Terminal; Manhattan Bridge|700; Vessel (structure); High Line@40.7480,-74.0048
OklahomaCity: Oklahoma City National Memorial; Devon Energy Center|1200; Oklahoma State Capitol; SkyDance Bridge@35.4565,-97.5165; Myriad Botanical Gardens
Omaha: Bob Kerrey Pedestrian Bridge@41.2655,-95.9225; Henry Doorly Zoo and Aquarium; First National Bank Tower (Omaha)@41.2593,-95.9380|900; Joslyn Art Museum
Orlando: Cinderella Castle@28.4195,-81.5812; Spaceship Earth (Epcot); Hogwarts Castle@28.4727,-81.4730; Lake Eola Park; The Wheel at ICON Park Orlando|700; Universal Studios Florida
Osaka: Osaka Castle; Dōtonbori; Tsūtenkaku; Umeda Sky Building; Shitennō-ji; Tempozan Ferris Wheel; Abeno Harukas|800
PalmSprings: Palm Springs Aerial Tramway@33.8129,-116.6386|2000; Forever Marilyn@33.8236,-116.5480; Palm Springs Visitors Center@33.8585,-116.5573; Kaufmann Desert House; Palm Springs Art Museum; San Gorgonio Pass wind farm|3500; Indian Canyons@33.7370,-116.5370|2500; Moorten Botanical Garden and Cactarium
Paris: Eiffel Tower|1300; Arc de Triomphe|700; Notre-Dame de Paris; Louvre Pyramid; Sacré-Cœur, Paris@48.8867,2.3431|700; Pont Alexandre III; Moulin Rouge; Panthéon; Palais Garnier; Centre Pompidou
Philadelphia: Independence Hall; Philadelphia City Hall|600; Philadelphia Museum of Art; Liberty Bell; Benjamin Franklin Bridge|1200; Boathouse Row; Love (Philadelphia)@39.9543,-75.1656
Phoenix: Camelback Mountain|2000; Papago Park@33.4560,-111.9480|1300; Desert Botanical Garden; South Mountain Park|3500; Arizona State Capitol; Heard Museum
Portland: St. Johns Bridge|1000; Portland Japanese Garden; International Rose Test Garden; Steel Bridge|700; Pioneer Courthouse Square; Pittock Mansion; White Stag sign; Tilikum Crossing; Powell's Books
Prague: Charles Bridge; Prague Castle|900; Prague astronomical clock; Church of Our Lady before Týn; Dancing House; Petřín Lookout Tower; St. Vitus Cathedral
PuertoVallarta: Church of Our Lady of Guadalupe, Puerto Vallarta@20.6095,-105.2331; Los Arcos (Mexico)@20.5450,-105.2890|1200; Playa de los Muertos@20.6000,-105.2390; Puerto Vallarta|900; Marietas Islands@20.7000,-105.5700|2500
Raleigh: North Carolina State Capitol; North Carolina Executive Mansion; Memorial Belltower@35.7860,-78.6633; Pullen Park; North Carolina Museum of Art
Reykjavik: Hallgrímskirkja|800; Harpa (concert hall); Sun Voyager; Perlan; Tjörnin
Rome: Colosseum; St. Peter's Basilica|900; Trevi Fountain; Pantheon, Rome; Roman Forum; Spanish Steps; Victor Emmanuel II Monument; Castel Sant'Angelo; Piazza Navona
Sacramento: California State Capitol; Tower Bridge (California)|700; Old Sacramento State Historic Park; Sutter's Fort; Crocker Art Museum; California State Railroad Museum
SanAntonio: Alamo Mission; San Antonio River Walk; Tower of the Americas|900; Mission San José y San Miguel de Aguayo; San Fernando Cathedral (San Antonio)@29.4244,-98.4940
SanDiego: Hotel del Coronado; Balboa Park (San Diego)|900; USS Midway Museum; San Diego–Coronado Bridge|1800; Cabrillo National Monument; Point Loma Lighthouse (new); Sunset Cliffs, San Diego|900; La Jolla Cove; San Diego Zoo@32.7353,-117.1490; Gaslamp Quarter, San Diego
SanFrancisco: Golden Gate Bridge|3000; Palace of Fine Arts; Transamerica Pyramid|900; Painted ladies|400; Coit Tower|700; Alcatraz Island|1800; San Francisco–Oakland Bay Bridge|1800; San Francisco City Hall; Ferry Building@37.7955,-122.3937; Lombard Street (San Francisco)@37.8021,-122.4187|400; Sutro Tower|1000; Salesforce Tower|900; Castro Theatre; Lands End (San Francisco)|700
SanJuan: Castillo San Felipe del Morro; Castillo San Cristóbal (San Juan); La Fortaleza; Old San Juan|700; Condado (Santurce)|800; Cathedral of San Juan Bautista (San Juan, Puerto Rico)@18.4660,-66.1180
SantaBarbara: Mission Santa Barbara@34.4383,-119.7139; Santa Barbara County Courthouse; Stearns Wharf; Santa Barbara Harbor; Butterfly Beach@34.4180,-119.6470; Moreton Bay Fig Tree (Santa Barbara, California)
SantaFe: Cathedral Basilica of St. Francis of Assisi (Santa Fe, New Mexico)@35.6866,-105.9365; Palace of the Governors; Loretto Chapel; San Miguel Chapel; Santa Fe Plaza; New Mexico Museum of Art@35.6880,-105.9385
Savannah: Forsyth Park; Cathedral Basilica of St. John the Baptist (Savannah, Georgia); Talmadge Memorial Bridge@32.0890,-81.1000|1200; Bonaventure Cemetery; Wormsloe Historic Site; River Street (Savannah, Georgia)@32.0812,-81.0900
Seattle: Space Needle|1500; Pike Place Market; Seattle Great Wheel; Museum of Pop Culture@47.6215,-122.3481; Smith Tower; Kerry Park (Seattle); Gas Works Park; Columbia Center|900; Fremont Troll
Seoul: Gyeongbokgung; N Seoul Tower|1500; Bukchon Hanok Village; Namdaemun; Dongdaemun Design Plaza; Lotte World Tower|1300; Changdeokgung; Heunginjimun
Singapore: Marina Bay Sands|1000; Merlion Park; Gardens by the Bay|800; Singapore Flyer; Raffles Hotel; Buddha Tooth Relic Temple and Museum@1.2815,103.8443; Jewel Changi Airport; Sentosa|1500
Sydney: Sydney Opera House|1200; Sydney Harbour Bridge|1500; Bondi Beach|900; Sydney Tower|900; Queen Victoria Building; Luna Park Sydney; Darling Harbour; Manly Beach|900
Tampa: Henry B. Plant Museum; Sunshine Skyway Bridge|2500; Tampa Riverwalk|900; Ybor City; Tampa Theatre; Busch Gardens Tampa Bay
Tokyo: Tokyo Tower|1300; Tokyo Skytree|1500; Sensō-ji; Shibuya Crossing; Meiji Shrine; Tokyo Imperial Palace; Tokyo Station; Rainbow Bridge (Tokyo)|1200; Tokyo Metropolitan Government Building; Kabukichō
Toronto: CN Tower|1500; Casa Loma; Royal Ontario Museum; Toronto City Hall; Distillery District@43.6503,-79.3596; Toronto Islands|1500; Gooderham Building; Rogers Centre
Tucson: Mission San Xavier del Bac; Saguaro National Park|5000; Pima County Courthouse; Arizona-Sonora Desert Museum; Sentinel Peak (Arizona); Mount Lemmon|3500
Tulsa: Golden Driller; Boston Avenue Methodist Church; Philbrook Museum of Art; BOK Tower|900; Blue Dome Historic District; Gathering Place
Vancouver: Lions Gate Bridge|1500; Canada Place; Science World (Vancouver); Stanley Park|1500; Gastown; Capilano Suspension Bridge; Granville Island; English Bay (Vancouver)|900; Vancouver Lookout@49.2846,-123.1120
Venice: Rialto Bridge; St Mark's Basilica; Doge's Palace; Bridge of Sighs@45.4341,12.3409; Santa Maria della Salute|600; Grand Canal (Venice)@45.4340,12.3300|900; San Giorgio Maggiore (church), Venice|700; Burano
Vienna: Schönbrunn Palace|700; St. Stephen's Cathedral, Vienna; Hofburg; Belvedere, Vienna; Karlskirche; Wiener Riesenrad; Vienna State Opera@48.2030,16.3690; Rathaus, Vienna
VirginiaBeach: Cape Henry Lighthouse; Virginia Beach Boardwalk@36.8500,-75.9750|1500; King Neptune (statue); First Landing State Park|1500
Washington: Washington Monument|1200; Lincoln Memorial; United States Capitol|900; White House; Jefferson Memorial|700; Washington National Cathedral; Smithsonian Institution Building; Vietnam Veterans Memorial
"""

def fetch(request):
    for _ in range(5):
        time.sleep(3)
        try:
            return json.load(urllib.request.urlopen(request, timeout=30))
        except urllib.error.HTTPError as error:
            if error.code != 429: raise
            wait = int(error.headers.get("Retry-After") or 30)
            print(f"Asked to wait {wait} s", file=sys.stderr)
            time.sleep(min(wait, 120) + 1)
    sys.exit("Wikipedia is busy. Try again later.")


root = pathlib.Path(__file__).parent.parent
cities = {c["id"]: c for c in json.load(open(root / "App/Cities.json"))}
wanted, places = {}, {}
for line in LANDMARKS.strip().splitlines():
    city, names = line.split(": ", 1)
    wanted[city] = []
    for entry in names.split("; "):
        entry, _, reach = entry.partition("|")
        name, _, spot = entry.partition("@")
        if spot: places[name] = tuple(map(float, spot.split(",")))
        wanted[city].append((name, int(reach or 450)))
# San Francisco is in both.
wanted["BayArea"] = wanted["SanFrancisco"] + wanted["BayArea"]
assert not set(wanted) - set(cities), set(wanted) - set(cities)
# The app goes by the photos alone in the rest.
print("No landmarks:", ", ".join(sorted(set(cities) - set(wanted))) or "none", file=sys.stderr)

titles = sorted({name for names in wanted.values() for name, _ in names} - set(places))
for start in range(0, len(titles), 50):
    batch, more = titles[start:start + 50], {}
    while True:
        query = {"action": "query", "format": "json", "formatversion": 2, "prop": "coordinates", "redirects": 1,
                 "colimit": 500, "titles": "|".join(batch), **more}
        request = urllib.request.Request("https://en.wikipedia.org/w/api.php?" + urllib.parse.urlencode(query),
                                         headers={"User-Agent": "city-landmarks/1.0"})
        reply = fetch(request)
        renamed = {r["from"]: r["to"] for r in reply["query"].get("normalized", []) + reply["query"].get("redirects", [])}
        found = {p["title"]: p["coordinates"][0] for p in reply["query"]["pages"] if p.get("coordinates")}
        for title in batch:
            end = title
            for _ in range(3): end = renamed.get(end, end)
            if end in found: places[title] = (found[end]["lat"], found[end]["lon"])
        if "continue" not in reply: break
        more = reply["continue"]

result = {}
for city, names in wanted.items():
    lat, lon = cities[city]["center"]
    kept = []
    for name, reach in names:
        if name not in places: print(f"{city}: no coordinates for {name}", file=sys.stderr); continue
        y, x = places[name]
        away = math.hypot(y - lat, (x - lon) * math.cos(math.radians(lat))) * 111
        if away > 80: print(f"{city}: {name} is {away:.0f} km away", file=sys.stderr); continue
        kept.append([round(y, 4), round(x, 4), reach])
    result[city] = kept
    if len(kept) < 2: print(f"{city}: only {len(kept)}", file=sys.stderr)
(root / "App/Landmarks.json").write_text("{\n" + ",\n".join(f'"{c}": {json.dumps(v)}' for c, v in sorted(result.items())) + "\n}\n")
print(sum(map(len, result.values())), "landmarks in", len(result), "cities")

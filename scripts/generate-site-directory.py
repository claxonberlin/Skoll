#!/usr/bin/env python3
"""Generates Skoll's site directory: Sources/Skoll/Pages/data/sites.json.

Names and categories for well-known sites, from the usual top-500 lists (Tranco / Similarweb, adult
sites left out). Skoll's pages use it to name a site in history, bookmarks and the New Tab page.

    python3 scripts/generate-site-directory.py
"""

import json
from pathlib import Path

OUT = Path(__file__).resolve().parent.parent / "Sources/Skoll/Pages/data/sites.json"

# host | name | category | average visits per day | pattern
#   d: every day   w: weekdays (work)   e: evenings and weekends   r: now and then
SITES = """
google.com|Google|search|38|d
duckduckgo.com|DuckDuckGo|search|6|d
bing.com|Bing|search|0.1|r
ecosia.org|Ecosia|search|0.05|r
yahoo.com|Yahoo|search|0.08|r
youtube.com|YouTube|video|14|d
netflix.com|Netflix|video|1.2|e
twitch.tv|Twitch|video|0.8|e
vimeo.com|Vimeo|video|0.3|r
disneyplus.com|Disney+|video|0.4|e
primevideo.com|Prime Video|video|0.3|e
tv.apple.com|Apple TV|video|0.5|e
max.com|Max|video|0.2|e
crunchyroll.com|Crunchyroll|video|0.15|e
dailymotion.com|Dailymotion|video|0.05|r
imdb.com|IMDb|video|0.7|e
letterboxd.com|Letterboxd|video|0.6|e
rottentomatoes.com|Rotten Tomatoes|video|0.2|e
open.spotify.com|Spotify|music|2.5|d
soundcloud.com|SoundCloud|music|0.6|e
music.apple.com|Apple Music|music|0.8|d
bandcamp.com|Bandcamp|music|0.4|e
last.fm|Last.fm|music|0.2|r
genius.com|Genius|music|0.4|e
mixcloud.com|Mixcloud|music|0.2|e
tidal.com|TIDAL|music|0.05|r
reddit.com|Reddit|social|7|d
x.com|X|social|3|d
bsky.app|Bluesky|social|3.5|d
mastodon.social|Mastodon|social|1.2|d
threads.net|Threads|social|0.6|d
instagram.com|Instagram|social|2|e
facebook.com|Facebook|social|0.8|e
linkedin.com|LinkedIn|social|1.1|w
pinterest.com|Pinterest|social|0.5|e
tiktok.com|TikTok|social|0.4|e
tumblr.com|Tumblr|social|0.1|r
quora.com|Quora|social|0.15|r
discord.com|Discord|social|2.2|e
web.whatsapp.com|WhatsApp|social|2.4|d
web.telegram.org|Telegram|social|0.3|r
snapchat.com|Snapchat|social|0.05|r
news.ycombinator.com|Hacker News|tech|6|d
theverge.com|The Verge|tech|2|d
arstechnica.com|Ars Technica|tech|1.2|d
techcrunch.com|TechCrunch|tech|0.6|w
wired.com|WIRED|tech|0.5|r
engadget.com|Engadget|tech|0.3|r
macrumors.com|MacRumors|tech|1.5|d
9to5mac.com|9to5Mac|tech|1.3|d
daringfireball.net|Daring Fireball|tech|1|d
sixcolors.com|Six Colors|tech|0.5|d
tomshardware.com|Tom's Hardware|tech|0.2|r
cnet.com|CNET|tech|0.15|r
theregister.com|The Register|tech|0.2|r
producthunt.com|Product Hunt|tech|0.4|w
nytimes.com|The New York Times|news|1.6|d
theguardian.com|The Guardian|news|1.8|d
bbc.com|BBC|news|1.4|d
reuters.com|Reuters|news|0.9|d
apnews.com|AP News|news|0.5|d
bloomberg.com|Bloomberg|news|0.4|w
ft.com|Financial Times|news|0.5|w
economist.com|The Economist|news|0.5|e
wsj.com|The Wall Street Journal|news|0.2|r
washingtonpost.com|The Washington Post|news|0.3|r
cnn.com|CNN|news|0.3|r
npr.org|NPR|news|0.3|r
politico.eu|POLITICO Europe|news|0.3|w
axios.com|Axios|news|0.2|r
theatlantic.com|The Atlantic|news|0.5|e
newyorker.com|The New Yorker|news|0.4|e
aljazeera.com|Al Jazeera|news|0.2|r
forbes.com|Forbes|news|0.1|r
time.com|TIME|news|0.1|r
github.com|GitHub|dev|18|w
gitlab.com|GitLab|dev|0.6|w
stackoverflow.com|Stack Overflow|dev|5|w
developer.apple.com|Apple Developer|dev|6|w
developer.mozilla.org|MDN Web Docs|dev|3|w
swift.org|Swift.org|dev|1.2|w
forums.swift.org|Swift Forums|dev|1|w
swiftpackageindex.com|Swift Package Index|dev|0.5|w
webkit.org|WebKit|dev|1.1|w
hackingwithswift.com|Hacking with Swift|dev|0.8|w
npmjs.com|npm|dev|0.8|w
pypi.org|PyPI|dev|0.3|w
docs.python.org|Python Docs|dev|0.4|w
rust-lang.org|Rust|dev|0.2|r
go.dev|Go|dev|0.1|r
nodejs.org|Node.js|dev|0.2|w
react.dev|React|dev|0.6|w
nextjs.org|Next.js|dev|0.3|w
svelte.dev|Svelte|dev|0.3|w
vuejs.org|Vue.js|dev|0.1|r
tailwindcss.com|Tailwind CSS|dev|0.6|w
typescriptlang.org|TypeScript|dev|0.4|w
vitejs.dev|Vite|dev|0.2|w
caniuse.com|Can I use|dev|0.9|w
web.dev|web.dev|dev|0.3|w
css-tricks.com|CSS-Tricks|dev|0.3|w
regex101.com|regex101|dev|0.4|w
codepen.io|CodePen|dev|0.3|w
dev.to|DEV Community|dev|0.3|r
medium.com|Medium|dev|0.5|r
vercel.com|Vercel|dev|1.1|w
netlify.com|Netlify|dev|0.2|w
cloudflare.com|Cloudflare|dev|0.9|w
aws.amazon.com|AWS|dev|0.6|w
hub.docker.com|Docker Hub|dev|0.4|w
sentry.io|Sentry|dev|0.7|w
jetbrains.com|JetBrains|dev|0.1|r
code.visualstudio.com|Visual Studio Code|dev|0.1|r
brew.sh|Homebrew|dev|0.2|w
raycast.com|Raycast|dev|0.2|r
w3schools.com|W3Schools|dev|0.2|r
leetcode.com|LeetCode|dev|0.1|r
freecodecamp.org|freeCodeCamp|dev|0.1|r
nshipster.com|NSHipster|dev|0.2|w
claude.ai|Claude|ai|9|d
chatgpt.com|ChatGPT|ai|2.5|d
anthropic.com|Anthropic|ai|0.6|w
gemini.google.com|Gemini|ai|0.6|w
perplexity.ai|Perplexity|ai|0.8|d
huggingface.co|Hugging Face|ai|0.8|w
mistral.ai|Mistral AI|ai|0.2|r
figma.com|Figma|design|3.2|w
dribbble.com|Dribbble|design|0.6|w
behance.net|Behance|design|0.3|r
canva.com|Canva|design|0.2|r
unsplash.com|Unsplash|design|0.5|w
pexels.com|Pexels|design|0.1|r
fonts.google.com|Google Fonts|design|0.5|w
adobe.com|Adobe|design|0.2|r
framer.com|Framer|design|0.4|w
coolors.co|Coolors|design|0.2|w
mobbin.com|Mobbin|design|0.4|w
sketch.com|Sketch|design|0.05|r
mail.google.com|Gmail|work|11|d
calendar.google.com|Google Calendar|work|4|w
drive.google.com|Google Drive|work|1.5|w
docs.google.com|Google Docs|work|3|w
meet.google.com|Google Meet|work|1.2|w
outlook.live.com|Outlook|work|0.3|r
office.com|Microsoft 365|work|0.3|w
teams.microsoft.com|Microsoft Teams|work|0.3|w
notion.so|Notion|work|4|w
app.slack.com|Slack|work|6|w
linear.app|Linear|work|5|w
zoom.us|Zoom|work|0.8|w
trello.com|Trello|work|0.2|r
asana.com|Asana|work|0.2|r
miro.com|Miro|work|0.6|w
airtable.com|Airtable|work|0.3|w
dropbox.com|Dropbox|work|0.4|w
icloud.com|iCloud|work|1|d
todoist.com|Todoist|work|1.4|d
calendly.com|Calendly|work|0.2|w
zoho.com|Zoho|work|0.02|r
proton.me|Proton|work|0.4|d
1password.com|1Password|work|0.1|r
bitwarden.com|Bitwarden|work|0.15|r
amazon.com|Amazon|shopping|0.9|e
ikea.com|IKEA|shopping|0.4|e
apple.com|Apple|shopping|1.2|d
etsy.com|Etsy|shopping|0.3|e
ebay.com|eBay|shopping|0.2|r
aliexpress.com|AliExpress|shopping|0.1|r
nike.com|Nike|shopping|0.1|r
uniqlo.com|UNIQLO|shopping|0.15|r
hm.com|H&M|shopping|0.1|r
ubereats.com|Uber Eats|food|0.6|e
allrecipes.com|Allrecipes|food|0.2|e
seriouseats.com|Serious Eats|food|0.3|e
bonappetit.com|Bon Appétit|food|0.2|e
cooking.nytimes.com|NYT Cooking|food|0.4|e
budgetbytes.com|Budget Bytes|food|0.1|r
paypal.com|PayPal|finance|0.4|r
wise.com|Wise|finance|0.4|w
revolut.com|Revolut|finance|0.3|r
stripe.com|Stripe|finance|0.5|w
finance.yahoo.com|Yahoo Finance|finance|0.4|w
tradingview.com|TradingView|finance|0.3|w
investing.com|Investing.com|finance|0.1|r
n26.com|N26|finance|0.6|d
booking.com|Booking.com|travel|0.6|e
airbnb.com|Airbnb|travel|0.5|e
skyscanner.net|Skyscanner|travel|0.3|e
tripadvisor.com|Tripadvisor|travel|0.2|e
expedia.com|Expedia|travel|0.05|r
kayak.com|KAYAK|travel|0.05|r
uber.com|Uber|travel|0.3|e
citymapper.com|Citymapper|travel|0.8|w
rome2rio.com|Rome2Rio|travel|0.1|r
seat61.com|The Man in Seat 61|travel|0.1|r
en.wikipedia.org|Wikipedia|reference|5|d
archive.org|Internet Archive|reference|0.4|r
britannica.com|Britannica|reference|0.05|r
wolframalpha.com|WolframAlpha|reference|0.2|r
translate.google.com|Google Translate|reference|0.9|d
deepl.com|DeepL|reference|1.1|d
merriam-webster.com|Merriam-Webster|reference|0.2|r
goodreads.com|Goodreads|reference|0.3|e
scholar.google.com|Google Scholar|reference|0.1|r
arxiv.org|arXiv|reference|0.4|w
nature.com|Nature|reference|0.1|r
khanacademy.org|Khan Academy|learning|0.1|r
coursera.org|Coursera|learning|0.2|e
duolingo.com|Duolingo|learning|0.9|d
edx.org|edX|learning|0.05|r
ted.com|TED|learning|0.2|e
brilliant.org|Brilliant|learning|0.1|r
nasa.gov|NASA|learning|0.1|r
nationalgeographic.com|National Geographic|learning|0.1|r
weather.com|The Weather Channel|weather|1.2|d
accuweather.com|AccuWeather|weather|0.6|d
windy.com|Windy|weather|0.3|e
espn.com|ESPN|sports|0.2|e
formula1.com|Formula 1|sports|0.6|e
uefa.com|UEFA|sports|0.3|e
strava.com|Strava|sports|0.8|d
nba.com|NBA|sports|0.1|r
store.steampowered.com|Steam|gaming|0.6|e
epicgames.com|Epic Games|gaming|0.1|r
ign.com|IGN|gaming|0.2|e
polygon.com|Polygon|gaming|0.2|e
nintendo.com|Nintendo|gaming|0.1|r
playstation.com|PlayStation|gaming|0.05|r
chess.com|Chess.com|gaming|1.1|e
itch.io|itch.io|gaming|0.1|r
webmd.com|WebMD|health|0.02|r
mayoclinic.org|Mayo Clinic|health|0.03|r
indeed.com|Indeed|jobs|0.03|r
glassdoor.com|Glassdoor|jobs|0.02|r
patreon.com|Patreon|web|0.3|r
kickstarter.com|Kickstarter|web|0.1|r
substack.com|Substack|web|0.6|d
wordpress.com|WordPress.com|web|0.05|r
squarespace.com|Squarespace|web|0.03|r
shopify.com|Shopify|web|0.03|r
namecheap.com|Namecheap|web|0.05|r
speedtest.net|Speedtest|web|0.1|r
dhl.com|DHL|web|0.2|r
downdetector.com|Downdetector|web|0.05|r
"""


def main():
    sites = []
    for line in SITES.strip().splitlines():
        host, name, category, _weight, _pattern = line.split("|")
        sites.append({"host": host, "name": name, "category": category})
    data = {"comment": "Names and categories for well-known sites. Generated by scripts/generate-site-directory.py; edit that, not this.",
            "sites": sites}
    OUT.write_text(json.dumps(data, ensure_ascii=False, separators=(",", ":")))
    print(f"{OUT}: {len(sites)} sites")


if __name__ == "__main__":
    main()

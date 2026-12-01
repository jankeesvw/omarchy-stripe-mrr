# Stripe MRR

Your monthly recurring revenue, sitting in the bar. Click it and the panel tells the rest of the story: the full figure, ARR, how many subscribers are active and in trial, and the ten latest payments. Each payment carries the flag of the country it came from, with the name of the country under the pointer. Click a payment and it opens in the Stripe dashboard.

![The panel, with the MRR up top and the latest payments under it](screenshots/panel.png)

There is also a chime. Flip the toggle in the panel and every new payment rings up on a cash register, drawer and all, whether the panel is open or not. That is either the best or the worst feature of this widget, depending on how your month is going.

And there is the Oligarchy switch. Flip that one and the panel stops being a panel and becomes a gold ingot: a crown, sparkles, the figures engraved into the metal, and a sheen that sweeps across when your pointer arrives. No further justification will be offered.

![The same panel, as a gold ingot](screenshots/gold.png)

## How MRR is computed

Stripe's dashboard shows MRR but the API does not hand it over, so this widget computes it the way Stripe describes it: active and past_due subscriptions count, trialing ones do not. Yearly, weekly and daily prices are normalised to a month: yearly prices divide by 12, weekly ones multiply by 52/12, daily ones by 365/12. Quantities count. Subscription-level discounts are applied: percent_off exactly, amount_off as a monthly approximation.

Two things cannot be valued from a subscription alone and are skipped, with the panel saying how many were: metered (usage-based) items, and tiered prices without a plain unit amount. If your revenue is mostly metered, this widget will undercount and you should know that going in.

Multiple currencies are not added up, because that would mean inventing an exchange rate. The largest currency is the headline; the others get a line each.

The "vs 30 days ago" line appears once the widget has been running long enough to have something to compare against. It keeps one MRR figure per day, locally.

## The period

Thirty days is the default, and the settings (the gear in the panel) change it to 7 or 365. Any other number of days from 1 to 365 works too:

```bash
omarchy bar set jankeesvw.stripe-mrr period 14 --json
```

The period is what the trend compares against. MRR itself does not depend on it. On an account without live subscriptions, where the headline is plain revenue, it is also the stretch of days that revenue is counted over. An account with more than 2000 charges in that stretch gets a plus behind the number of payments, because the widget stops counting there.

## Setup

You need a Stripe API key. Make a restricted one rather than pasting your secret key:

1. Stripe Dashboard, Developers, API keys, Create restricted key
2. Give it **Read** access to **Subscriptions** and **Charges**, and nothing else
3. Open the panel, press the gear, paste the key

![The settings view, with the three steps and the key field](screenshots/settings.png)

The key is stored in `~/.config/omarchy-stripe-mrr/` (directory mode 700, file 600) and never leaves this machine except in the Authorization header to `api.stripe.com`. It is never passed as a command argument, so it does not show up in the process list. A test key (`rk_test_...`) works too and gets a TEST badge in the panel.

## Installing

```bash
omarchy plugin add https://github.com/jankeesvw/omarchy-stripe-mrr
omarchy plugin enable jankeesvw.stripe-mrr
omarchy bar move jankeesvw.stripe-mrr --section right
```

## Requirements

- Omarchy Quattro (4.x)
- `jq` and `curl` (standard on Omarchy)
- `pw-play` for the chime (part of PipeWire, standard on Omarchy)

## The numbers refresh

Every five minutes, and each time the panel opens. The chime check rides along with the refresh, so a payment rings within five minutes of landing, not instantly. Stripe rate limits are nowhere near either way.

## Removing it

```bash
omarchy plugin remove jankeesvw.stripe-mrr
```

That leaves two things behind, and you should know what they are: your API key in `~/.config/omarchy-stripe-mrr/`, and a small revenue history (one MRR figure per day, plus the timestamp of the newest payment seen) in `~/.cache/omarchy-stripe-mrr/`. To delete those too:

```bash
rm -rf ~/.config/omarchy-stripe-mrr ~/.cache/omarchy-stripe-mrr
```

While you are at it, consider deleting the restricted key in the Stripe dashboard as well; a key that nothing uses should not stay valid.

## The script on its own

`bin/stripe-mrr` works without the panel. Everything comes out as JSON:

```bash
bin/stripe-mrr status
bin/stripe-mrr summary
bin/stripe-mrr summary 7   # trend over the last week
printf '%s' '{"key":"rk_live_..."}' | bin/stripe-mrr auth
bin/stripe-mrr logout
bin/stripe-mrr demo on   # invented data, for screenshots
```

## Licence

MIT

The cash register is [Cash Register Fake](https://freesound.org/s/184438/) by CapsLok, CC0, trimmed and converted to mono.

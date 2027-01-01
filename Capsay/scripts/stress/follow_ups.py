"""Follow-ups after any kind of request: follow_ups.py <binary> <model>. Never touches the screen.
Each: the last request, what was done, what is said next, the kind, and patterns the full request must match."""
import sys, json, subprocess, re, time
T = ("set a timer for 5 minutes", "Timer set for 5 minutes")
R = ("remind me to call mom at 5 pm", "Reminder set: Call mom, today at 5:00 PM")
CASES = [
    (*T, "make it 10", "change", r"timer.*\b10 min"),
    (*T, "set another one for 20 minutes", "again", r"timer.*\b20 min"),
    (*R, "actually make that 6", "change", r"remind.*call mom.*\b6"),
    (*R, "tomorrow instead", "change", r"remind.*call mom.*tomorrow"),
    ("play Drake", "Playing Drake", "no, Kendrick Lamar", "change", r"play kendrick"),
    ("what's the weather in Boston", "Boston is 41 and cloudy", "what about New York", "either", r"weather.*new york"),
    ("text Mom I'm running late", "Sent to Mom: I'm running late", "send the same thing to Dad", "again", r"text dad.*running late|send.*running late.*dad"),
    ("search YouTube for lo-fi beats", "Opened YouTube", "no, make it jazz", "change", r"youtube.*jazz"),
    ("open Spotify", "Opened Spotify", "turn the volume down", "new", None),
    (*T, "what's the capital of France", "new", None),
    (*T, "thanks", "new", None),
    (*R, "open my calendar", "new", None),
    # Written before the first run, not tuned on.
    ("add dentist appointment to my calendar friday at 3 pm", "Added Dentist, Friday at 3:00 PM", "wait, it's at 4", "change", r"dentist.*friday.*\b4"),
    ("add dentist appointment to my calendar friday at 3 pm", "Added Dentist, Friday at 3:00 PM", "move it to monday", "change", r"dentist.*monday.*\b3"),
    ("wake me up at 7", "Alarm set for 7:00 AM", "make it 7 30", "change", r"wake me.*7[: ]?30"),
    ("directions to the airport", "Opened directions in Maps", "actually to Target", "change", r"directions to target"),
    ("text Jake are you coming tonight", "Not sent.", "say tomorrow instead of tonight", "change", r"jake.*coming tomorrow"),
    ("find sushi places near me", "Searched for sushi places near me", "how about pizza", "either", r"pizza.*near me"),
    ("how many calories are in a banana", "About 105", "and an apple", "again", r"calories.*apple"),
    ("open Notes and write a poem about cats", "Wrote the poem", "do one about dogs too", "again", r"poem.*dogs"),
    ("set brightness to 50 percent", "Brightness set to 50%", "a little more, 70", "change", r"brightness.*70"),
    ("order a large pepperoni pizza on dominos", "Added to the cart", "change it to a medium", "change", r"medium.*pepperoni|pepperoni.*medium"),
    ("play some music", "Playing", "text Sam I'm outside", "new", None),
    ("search for running shoes on Amazon", "Opened Amazon", "take a screenshot", "new", None),
    ("open Safari", "Opened Safari", "that's cool", "new", None),
    (*T, "how long do eggs take to boil", "new", None),
    # About the screen, not the last request: these must stay as they are.
    ("search for running shoes on Amazon", "Opened Amazon", "click the first one", "new", None),
    ("search for running shoes on Amazon", "Opened Amazon", "scroll down a bit more", "new", None),
    ("open the Wikipedia page on black holes", "Opened Wikipedia", "what does it say about Hawking", "new", None),
    ("open the Wikipedia page on black holes", "Opened Wikipedia", "summarize this page", "new", None),
    ("open Notes", "Opened Notes", "type buy milk and eggs", "new", None),
    ("play Drake", "Playing Drake", "make it louder", "new", None),
    ("open Mail", "Opened Mail", "reply to that and say sounds good", "new", None),
    ("open Safari", "Opened Safari", "go to the second tab", "new", None),
    ("play Drake", "Playing Drake", "who is this song by", "new", None),
    (*T, "and open Spotify", "new", None),
    (*R, "also play some jazz", "new", None),
    # More changes, not tuned on.
    ("type see you at 5", "Typed", "no, 6", "change", r"type see you at 6"),
    ("remind me to take out the trash tonight at 8", "Reminder set", "and one for tomorrow too", "again", r"trash.*tomorrow|tomorrow.*trash"),
    ("open the New York Times website", "Opened nytimes.com", "I meant the Washington Post", "change", r"open.*washington post"),
    ("make a note that the wifi password is on the fridge", "Saved the note", "it's on the desk actually", "change", r"note.*wifi.*desk"),
    ("translate good morning to Spanish", "Buenos días", "now in French", "either", r"good morning.*french"),
    # Written after the rules were set, to check them.
    ("play Drake", "Playing Drake", "then remind me to stretch in 20 minutes", "new", None),
    ("open Safari", "Opened Safari", "press enter", "new", None),
    ("search YouTube for lo-fi beats", "Opened YouTube", "read the top comment", "new", None),
    ("text Mom I'm running late", "Sent to Mom: I'm running late", "what did she say", "new", None),
    ("play Drake", "Playing Drake", "something by Adele instead", "change", r"play.*adele"),
    ("set an alarm for 6 am", "Alarm set for 6:00 AM", "and another at 6 30", "again", r"alarm.*6[: ]?30"),
    ("remind me to buy flowers on friday", "Reminder set", "for saturday I mean", "change", r"flowers.*saturday"),
    ("search for flights to Denver on Google", "Searched", "to Chicago", "either", r"flights to chicago"),
]
start = time.time()
from sim_tasks import only; only(sys.argv[2])
out = subprocess.run([sys.argv[1], "--try-follow", sys.argv[2], json.dumps([c[:3] for c in CASES])], capture_output=True, text=True).stdout.strip().split("\n")
good = 0
for (last, _, words, kind, want), got in zip(CASES, out):
    k, _, full = got.partition("\t")
    # A second search or question takes nobody's place, so there "again" and "change" are the same.
    ok = (k == "new") if kind == "new" else (k == kind or kind == "either" and k != "new") and re.search(want, full, re.I) is not None
    good += ok
    print("PASS" if ok else "FAIL", last, "+", words, "->", got.replace("\t", ": "), "" if ok else f"(wanted {kind} {want})")
print(f"{good}/{len(CASES)} on {sys.argv[2]} in {time.time() - start:.0f}s")

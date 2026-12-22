"""The --demo library: public-domain books, collections, requests and search results.

Book fields: title, authors, year, added (days ago), then optionally status and percent
(0-100), series and index, chapters (a count or a list of titles; "# Part" starts a part),
text (the book's own opening), about, genres, collections, language, rating, and
cover = (style, background, foreground, accent) or None for a book without one.
"""

HOLMES, OZ, BARSOOM = "Sherlock Holmes", "Oz", "Barsoom"

BOOKS = [
    # ---- Sherlock Holmes ----
    dict(title="A Study in Scarlet", authors=["Arthur Conan Doyle"], year=1887, added=60, status="read", percent=100,
         series=HOLMES, index="1", rating=4, genres=["Mystery"], collections=["Favourites"],
         cover=("frame", "#7a1f23", "#f4ead7", "#d9b36c"),
         about="Dr John Watson, home from Afghanistan and looking for cheap lodgings, takes rooms at 221B Baker Street with a "
               "young man who beats corpses with a stick and calls himself the world's only consulting detective. A body in an "
               "empty house off the Brixton Road gives them their first case.",
         chapters=["# Part I: Reminiscences of John H. Watson, M.D.", "Mr. Sherlock Holmes", "The Science of Deduction",
                   "The Lauriston Garden Mystery", "What John Rance Had to Tell", "Our Advertisement Brings a Visitor",
                   "Tobias Gregson Shows What He Can Do", "Light in the Darkness", "# Part II: The Country of the Saints",
                   "On the Great Alkali Plain", "The Flower of Utah", "John Ferrier Talks with the Prophet", "A Flight for Life",
                   "The Avenging Angels", "A Continuation of the Reminiscences of John Watson, M.D.", "The Conclusion"],
         text="In the year 1878 I took my degree of Doctor of Medicine of the University of London, and proceeded to Netley to go "
              "through the course prescribed for surgeons in the army. Having completed my studies there, I was duly attached to the "
              "Fifth Northumberland Fusiliers as Assistant Surgeon. The regiment was stationed in India at the time, and before I "
              "could join it, the second Afghan war had broken out. On landing at Bombay, I learned that my corps had advanced "
              "through the passes, and was already deep in the enemy's country."),
    dict(title="The Sign of the Four", authors=["Arthur Conan Doyle"], year=1890, added=59, status="read", percent=100,
         series=HOLMES, index="2", rating=4, genres=["Mystery"], cover=("arch", "#21384a", "#f3e9d2", "#c9963f"),
         about="Mary Morstan receives one large and lustrous pearl a year from an unknown sender, and now a letter asking her to "
               "meet him. Holmes and Watson follow her into a tangle of stolen treasure, a wooden-legged man and a chase down "
               "the Thames.",
         chapters=["The Science of Deduction", "The Statement of the Case", "In Quest of a Solution", "The Story of the Bald-Headed Man",
                   "The Tragedy of Pondicherry Lodge", "Sherlock Holmes Gives a Demonstration", "The Episode of the Barrel",
                   "The Baker Street Irregulars", "A Break in the Chain", "The End of the Islander", "The Great Agra Treasure",
                   "The Strange Story of Jonathan Small"],
         text="Sherlock Holmes took his bottle from the corner of the mantelpiece, and his hypodermic syringe from its neat morocco "
              "case. With his long, white, nervous fingers he adjusted the delicate needle and rolled back his left shirtcuff. For "
              "some little time his eyes rested thoughtfully upon the sinewy forearm and wrist, all dotted and scarred with "
              "innumerable puncture-marks."),
    dict(title="The Adventures of Sherlock Holmes", authors=["Arthur Conan Doyle"], year=1892, added=58, status="reading", percent=42,
         read_days=0.1, series=HOLMES, index="3", genres=["Mystery", "Short stories"], collections=["Favourites", "Winter reading"],
         cover=("band", "#2f4b3c", "#f6efdf", "#e0a83a"),
         about="Twelve cases from the files of Baker Street, from the photograph that Irene Adler refused to give up to the "
               "locked bedroom at Stoke Moran. The collection that made Holmes famous.",
         chapters=["A Scandal in Bohemia", "The Red-Headed League", "A Case of Identity", "The Boscombe Valley Mystery",
                   "The Five Orange Pips", "The Man with the Twisted Lip", "The Adventure of the Blue Carbuncle",
                   "The Adventure of the Speckled Band", "The Adventure of the Engineer's Thumb", "The Adventure of the Noble Bachelor",
                   "The Adventure of the Beryl Coronet", "The Adventure of the Copper Beeches"],
         text="To Sherlock Holmes she is always the woman. I have seldom heard him mention her under any other name. In his eyes she "
              "eclipses and predominates the whole of her sex. It was not that he felt any emotion akin to love for Irene Adler. All "
              "emotions, and that one particularly, were abhorrent to his cold, precise but admirably balanced mind. He was, I take "
              "it, the most perfect reasoning and observing machine that the world has seen, but as a lover he would have placed "
              "himself in a false position. He never spoke of the softer passions, save with a gibe and a sneer."),
    dict(title="The Memoirs of Sherlock Holmes", authors=["Arthur Conan Doyle"], year=1893, added=57, series=HOLMES, index="4",
         genres=["Mystery", "Short stories"], cover=("band", "#5b3a55", "#f6efdf", "#d8b25a"),
         about="A racehorse vanishes on Dartmoor, a clerk is paid too well for copying, and Professor Moriarty waits at the "
               "Reichenbach Falls. Conan Doyle meant this to be the last book about Holmes.",
         chapters=["Silver Blaze", "The Yellow Face", "The Stock-Broker's Clerk", "The \"Gloria Scott\"", "The Musgrave Ritual",
                   "The Reigate Squires", "The Crooked Man", "The Resident Patient", "The Greek Interpreter", "The Naval Treaty",
                   "The Final Problem"],
         text="\"I am afraid, Watson, that I shall have to go,\" said Holmes, as we sat down together to our breakfast one morning. "
              "\"Go! Where to?\" \"To Dartmoor; to King's Pyland.\" I was not surprised. Indeed, my only wonder was that he had not "
              "already been mixed up in this extraordinary case, which was the one topic of conversation through the length and "
              "breadth of England."),
    dict(title="The Hound of the Baskervilles", authors=["Arthur Conan Doyle"], year=1902, added=2, series=HOLMES, index="5",
         status="want_to_read", genres=["Mystery", "Gothic"], collections=["Winter reading"],
         cover=("hills", "#1f2a33", "#f0ece0", "#8aa06a"),
         about="Sir Charles Baskerville is dead on the edge of the moor, his face twisted with terror, and beside the body are the "
               "footprints of a gigantic hound. Watson goes down to Devon with the new heir while Holmes, he believes, stays in London.",
         chapters=["Mr. Sherlock Holmes", "The Curse of the Baskervilles", "The Problem", "Sir Henry Baskerville", "Three Broken Threads",
                   "Baskerville Hall", "The Stapletons of Merripit House", "First Report of Dr. Watson",
                   "The Light upon the Moor", "Extract from the Diary of Dr. Watson",
                   "The Man on the Tor", "Death on the Moor", "Fixing the Nets", "The Hound of the Baskervilles", "A Retrospection"],
         text="Mr. Sherlock Holmes, who was usually very late in the mornings, save upon those not infrequent occasions when he was up "
              "all night, was seated at the breakfast table. I stood upon the hearth-rug and picked up the stick which our visitor "
              "had left behind him the night before. It was a fine, thick piece of wood, bulbous-headed, of the sort which is known "
              "as a \"Penang lawyer.\" Just under the head was a broad silver band nearly an inch across."),
    # ---- Oz ----
    dict(title="The Wonderful Wizard of Oz", authors=["L. Frank Baum"], year=1900, added=45, status="read", percent=100, rating=5,
         series=OZ, index="1", genres=["Fantasy", "Children's"], collections=["Favourites"],
         cover=("sun", "#2e7d5b", "#fdf6e3", "#f2c14e"),
         about="A cyclone lifts Dorothy's house off the Kansas prairie and sets it down in a country of witches, Winkies and "
               "Munchkins. The only person who can send her home lives in the Emerald City, at the end of a yellow brick road.",
         chapters=["The Cyclone", "The Council with the Munchkins", "How Dorothy Saved the Scarecrow", "The Road Through the Forest",
                   "The Rescue of the Tin Woodman", "The Cowardly Lion", "The Journey to the Great Oz", "The Deadly Poppy Field",
                   "The Queen of the Field Mice", "The Guardian of the Gate", "The Wonderful City of Oz", "The Search for the Wicked Witch"],
         text="Dorothy lived in the midst of the great Kansas prairies, with Uncle Henry, who was a farmer, and Aunt Em, who was the "
              "farmer's wife. Their house was small, for the lumber to build it had to be carried by wagon many miles. There were "
              "four walls, a floor and a roof, which made one room; and this room contained a rusty looking cookstove, a cupboard "
              "for the dishes, a table, three or four chairs, and the beds. When Dorothy stood in the doorway and looked around, she "
              "could see nothing but the great gray prairie on every side."),
    dict(title="The Marvelous Land of Oz", authors=["L. Frank Baum"], year=1904, added=44, status="reading", percent=8, read_days=6,
         series=OZ, index="2", genres=["Fantasy", "Children's"], cover=("sun", "#6b4c9a", "#fdf6e3", "#f29e4c"),
         about="Tip, a boy raised by the old witch Mombi, builds a man with a pumpkin for a head and runs away to the Emerald City, "
               "where General Jinjur's army of girls is about to depose the Scarecrow.",
         chapters=["Tip Manufactures a Pumpkinhead", "The Marvelous Powder of Life", "The Flight of the Fugitives",
                   "Tip Makes an Experiment in Magic", "The Awakening of the Saw-Horse", "Jack Pumpkinhead's Ride to the Emerald City",
                   "His Majesty the Scarecrow", "Gen. Jinjur's Army of Revolt"],
         text="In the Country of the Gillikins, which is at the North of the Land of Oz, lived a youth called Tip. There was more to "
              "his name than that, for old Mombi often declared that his whole name was Tippetarius; but no one was expected to say "
              "such a long word when \"Tip\" would do just as well."),
    dict(title="Ozma of Oz", authors=["L. Frank Baum"], year=1907, added=1, series=OZ, index="3", genres=["Fantasy", "Children's"],
         cover=("sun", "#b5485d", "#fdf6e3", "#f7d488"),
         about="Washed overboard in a chicken coop, Dorothy lands on the shore of Ev with a talking hen named Billina, meets a "
               "clockwork man called Tiktok, and joins Princess Ozma against the Nome King.",
         chapters=["The Girl in the Chicken Coop", "The Yellow Hen", "Letters in the Sand", "Tiktok the Machine Man",
                   "Dorothy Opens the Dinner Pail", "The Heads of Langwidere", "Ozma of Oz to the Rescue", "The Hungry Tiger"],
         text="The wind blew hard and joggled the water of the ocean, sending ripples across its surface. Then the wind pushed the "
              "edges of the ripples until they became waves, and shoved the waves around until they became billows."),
    # ---- Barsoom ----
    dict(title="A Princess of Mars", authors=["Edgar Rice Burroughs"], year=1917, added=30, status="on_hold", percent=27, read_days=20,
         series=BARSOOM, index="1", genres=["Science fiction", "Adventure"], cover=("orbit", "#8c3a1f", "#fbeedb", "#f2b880"),
         about="John Carter, late captain of the Confederate army, falls into a trance in an Arizona cave and wakes on Mars, where "
               "his strength makes him a chieftain among the green Tharks and Dejah Thoris, Princess of Helium, is their captive.",
         chapters=["On the Arizona Hills", "The Escape of the Dead", "My Advent on Mars", "A Prisoner", "I Elude My Watch Dog",
                   "A Fight That Won Friends", "Child-Raising on Mars", "A Fair Captive from the Sky", "I Learn the Language",
                   "Champion and Chief", "With Dejah Thoris", "A Prisoner with Power"],
         text="I am a very old man; how old I do not know. Possibly I am a hundred, possibly more; but I cannot tell because I have "
              "never aged as other men, nor do I remember any childhood. So far as I can recollect I have always been a man, a man of "
              "about thirty. I appear today as I did forty years and more ago, and yet I feel that I cannot go on living forever; "
              "that some day I shall die the real death from which there is no resurrection."),
    dict(title="The Gods of Mars", authors=["Edgar Rice Burroughs"], year=1918, added=29, series=BARSOOM, index="2",
         genres=["Science fiction", "Adventure"], cover=("orbit", "#23395b", "#fbeedb", "#e07a5f"),
         about="Ten years after he was torn from Mars, John Carter returns to find himself in the Valley Dor, the Martian heaven "
               "from which no one is permitted to come back.",
         chapters=["The Plant Men", "A Forest Battle", "The Chamber of Mystery", "Thuvia", "Corridors of Peril", "The Black Pirates of Barsoom",
                   "A Fair Goddess", "The Depths of Omean", "Issus, Goddess of Life Eternal", "The Prison Isle of Shador"],
         text="As I stood upon the bluff before my cottage on that clear cold night in the early part of March, 1886, the noble Hudson "
              "flowing like the grey and silent spectre of a dead river below me, I felt again the strange, compelling influence of the "
              "mighty god of war, my beloved Mars."),
    dict(title="The Warlord of Mars", authors=["Edgar Rice Burroughs"], year=1919, added=28, series=BARSOOM, index="3",
         genres=["Science fiction", "Adventure"], cover=("orbit", "#3d2b3d", "#fbeedb", "#d9a441"),
         about="Dejah Thoris is locked in the Temple of the Sun behind a door that opens once a year. Carter follows her captors "
               "from the south pole of Mars to the frozen north.",
         chapters=["On the River Iss", "Under the Mountains", "The Temple of the Sun", "The Secret Tower", "On the Kaolian Road",
                   "A Hero in Kaol", "New Allies", "Through the Carrion Caves"],
         text="In the shadows of the forest that flanks the crimson plain by the side of the Lost Sea of Korus in the Valley Dor, "
              "beneath the hurtling moons of Mars, speeding their meteoric way close above the bosom of the dying planet, I crept "
              "stealthily along the trail of a shadowy form that hugged the darker places with a persistency that proclaimed the "
              "sinister nature of its errand."),
    # ---- Standalone ----
    dict(title="Pride and Prejudice", authors=["Jane Austen"], year=1813, added=90, status="reading", percent=71, read_days=1.2,
         genres=["Romance", "Classics"], collections=["Favourites", "Book club"], cover=("frame", "#e9dcc3", "#3a2f2a", "#a4554a"),
         about="Mrs Bennet has five unmarried daughters and a new neighbour with four or five thousand a year. Elizabeth, the second "
               "of them, overhears what Mr Bingley's proud friend thinks of her and resolves to dislike him.",
         chapters=24,
         text="It is a truth universally acknowledged, that a single man in possession of a good fortune, must be in want of a wife. "
              "However little known the feelings or views of such a man may be on his first entering a neighbourhood, this truth is so "
              "well fixed in the minds of the surrounding families, that he is considered as the rightful property of some one or "
              "other of their daughters. \"My dear Mr. Bennet,\" said his lady to him one day, \"have you heard that Netherfield Park "
              "is let at last?\" Mr. Bennet replied that he had not. \"But it is,\" returned she; \"for Mrs. Long has just been here, "
              "and she told me all about it.\" Mr. Bennet made no answer."),
    dict(title="Moby-Dick; or, The Whale", authors=["Herman Melville"], year=1851, added=80, status="reading", percent=13, read_days=3,
         genres=["Classics", "Adventure"], collections=["Book club"], cover=("waves", "#dfe6e4", "#1f3440", "#3f6f7f"),
         about="Ishmael signs on to the whaler Pequod for want of money and anything better to do ashore. Her captain has lost a leg to "
               "a white whale, and is not interested in any other.",
         chapters=["Loomings", "The Carpet-Bag", "The Spouter-Inn", "The Counterpane", "Breakfast", "The Street", "The Chapel", "The Pulpit",
                   "The Sermon", "A Bosom Friend", "Nightgown", "Biographical", "Wheelbarrow", "Nantucket", "Chowder", "The Ship",
                   "The Ramadan", "His Mark", "The Prophet", "All Astir"],
         text="Call me Ishmael. Some years ago, never mind how long precisely, having little or no money in my purse, and nothing "
              "particular to interest me on shore, I thought I would sail about a little and see the watery part of the world. It is a "
              "way I have of driving off the spleen and regulating the circulation. Whenever I find myself growing grim about the "
              "mouth; whenever it is a damp, drizzly November in my soul; whenever I find myself involuntarily pausing before coffin "
              "warehouses, and bringing up the rear of every funeral I meet; then, I account it high time to get to sea as soon as I "
              "can. This is my substitute for pistol and ball."),
    dict(title="Frankenstein; or, The Modern Prometheus", authors=["Mary Wollstonecraft Shelley"], year=1818, added=75, status="read",
         percent=100, rating=5, genres=["Gothic", "Science fiction"], collections=["Book club"],
         cover=("type", "#1d1f21", "#e8e4d9", "#9fb8ad"),
         about="An Arctic explorer takes a half-dead man off the ice and listens to his story: how he learned to give life to dead "
               "matter, and what he owed to the creature he made and abandoned.",
         chapters=["Letter 1", "Letter 2", "Letter 3", "Letter 4", "Chapter 1", "Chapter 2", "Chapter 3", "Chapter 4", "Chapter 5", "Chapter 6"],
         text="You will rejoice to hear that no disaster has accompanied the commencement of an enterprise which you have regarded with "
              "such evil forebodings. I arrived here yesterday, and my first task is to assure my dear sister of my welfare and "
              "increasing confidence in the success of my undertaking. I am already far north of London, and as I walk in the streets "
              "of Petersburgh, I feel a cold northern breeze play upon my cheeks, which braces my nerves and fills me with delight."),
    dict(title="Dracula", authors=["Bram Stoker"], year=1897, added=70, status="abandoned", percent=35, read_days=40, rating=2,
         genres=["Gothic", "Horror"], collections=["Winter reading"], cover=("hills", "#3b0f14", "#f2e3d5", "#a02c2c"),
         about="Jonathan Harker travels to the Carpathians to sell a London house to a count who casts no reflection. The rest is told "
               "in the diaries, letters and telegrams of the people trying to stop what he let in.",
         chapters=["Jonathan Harker's Journal", "Jonathan Harker's Journal Continued", "Letters, Etc.", "Mina Murray's Journal",
                   "Cutting from \"The Dailygraph\"", "Dr. Seward's Diary", "Lucy Westenra's Diary", "Mina Harker's Journal"],
         text="Left Munich at 8:35 P.M., on 1st May, arriving at Vienna early next morning; should have arrived at 6:46, but train was an "
              "hour late. Buda-Pesth seems a wonderful place, from the glimpse which I got of it from the train and the little I could "
              "walk through the streets. I feared to go very far from the station, as we had arrived late and would start as near the "
              "correct time as possible. The impression I had was that we were leaving the West and entering the East."),
    dict(title="Alice's Adventures in Wonderland", authors=["Lewis Carroll"], year=1865, added=66, status="read", percent=100, rating=5,
         genres=["Fantasy", "Children's"], cover=("checks", "#f3ecdc", "#26364d", "#c8553d"),
         about="Alice follows a rabbit with a waistcoat-pocket down a hole and into a country where the tea party never ends and the "
               "Queen's answer to everything is an execution.",
         chapters=["Down the Rabbit-Hole", "The Pool of Tears", "A Caucus-Race and a Long Tale", "The Rabbit Sends in a Little Bill",
                   "Advice from a Caterpillar", "Pig and Pepper", "A Mad Tea-Party", "The Queen's Croquet-Ground", "The Mock Turtle's Story",
                   "The Lobster Quadrille", "Who Stole the Tarts?", "Alice's Evidence"],
         text="Alice was beginning to get very tired of sitting by her sister on the bank, and of having nothing to do: once or twice "
              "she had peeped into the book her sister was reading, but it had no pictures or conversations in it, \"and what is the use "
              "of a book,\" thought Alice \"without pictures or conversations?\" So she was considering in her own mind, as well as she "
              "could, for the hot day made her feel very sleepy and stupid, whether the pleasure of making a daisy-chain would be worth "
              "the trouble of getting up and picking the daisies, when suddenly a White Rabbit with pink eyes ran close by her."),
    dict(title="A Tale of Two Cities", authors=["Charles Dickens"], year=1859, added=50, genres=["Historical", "Classics"],
         cover=("split", "#22303c", "#f4efe4", "#b23a3a"),
         about="Dr Manette is released after eighteen years in the Bastille. In London his daughter marries a French aristocrat who has "
               "given up his name, and the Revolution comes to collect him anyway.",
         chapters=["# Book the First: Recalled to Life", "The Period", "The Mail", "The Night Shadows", "The Preparation", "The Wine-Shop",
                   "The Shoemaker", "# Book the Second: The Golden Thread", "Five Years Later", "A Sight", "A Disappointment",
                   "Congratulatory", "The Jackal", "Hundreds of People", "# Book the Third: The Track of a Storm", "In Secret",
                   "The Grindstone", "The Shadow", "Calm in Storm"],
         text="It was the best of times, it was the worst of times, it was the age of wisdom, it was the age of foolishness, it was the "
              "epoch of belief, it was the epoch of incredulity, it was the season of Light, it was the season of Darkness, it was the "
              "spring of hope, it was the winter of despair. We had everything before us, we had nothing before us, we were all going "
              "direct to Heaven, we were all going direct the other way. There were a king with a large jaw and a queen with a plain "
              "face, on the throne of England; there were a king with a large jaw and a queen with a fair face, on the throne of France."),
    dict(title="Jane Eyre", authors=["Charlotte Brontë"], year=1847, added=48, status="want_to_read", genres=["Romance", "Gothic"],
         collections=["Winter reading"], cover=("arch", "#4b4453", "#f5ede0", "#c08497"), chapters=20,
         about="An orphan with a temper grows up at Lowood school and goes as governess to Thornfield Hall, where the master is often "
               "away and someone laughs at night on the third floor.",
         text="There was no possibility of taking a walk that day. We had been wandering, indeed, in the leafless shrubbery an hour in the "
              "morning; but since dinner the cold winter wind had brought with it clouds so sombre, and a rain so penetrating, that "
              "further out-door exercise was now out of the question. I was glad of it: I never liked long walks, especially on chilly "
              "afternoons: dreadful to me was the coming home in the raw twilight, with nipped fingers and toes."),
    dict(title="The Time Machine", authors=["H. G. Wells"], year=1895, added=20, status="read", percent=100, rating=4,
         genres=["Science fiction"], cover=("orbit", "#e4dcc8", "#2d3142", "#bf6b3f"), chapters=12,
         about="A Victorian inventor rides to the year 802,701 and finds the gentle Eloi living in the ruins of our cities. It takes "
               "him one night to work out what they are afraid of.",
         text="The Time Traveller (for so it will be convenient to speak of him) was expounding a recondite matter to us. His pale grey "
              "eyes shone and twinkled, and his usually pale face was flushed and animated. The fire burnt brightly, and the soft "
              "radiance of the incandescent lights in the lilies of silver caught the bubbles that flashed and passed in our glasses."),
    dict(title="The War of the Worlds", authors=["H. G. Wells"], year=1898, added=0.2, genres=["Science fiction"],
         cover=("sun", "#2b2d42", "#edf2f4", "#d1495b"),
         about="A cylinder falls on Horsell Common and the lid begins to unscrew. Within days the roads out of London are full.",
         chapters=["# Book One: The Coming of the Martians", "The Eve of the War", "The Falling Star", "On Horsell Common",
                   "The Cylinder Opens", "The Heat-Ray", "The Heat-Ray in the Chobham Road", "How I Reached Home", "Friday Night",
                   "# Book Two: The Earth Under the Martians", "Under Foot", "What We Saw from the Ruined House", "The Days of Imprisonment",
                   "The Death of the Curate", "The Stillness"],
         text="No one would have believed in the last years of the nineteenth century that this world was being watched keenly and closely "
              "by intelligences greater than man's and yet as mortal as his own; that as men busied themselves about their various "
              "concerns they were scrutinised and studied, perhaps almost as narrowly as a man with a microscope might scrutinise the "
              "transient creatures that swarm and multiply in a drop of water. With infinite complacency men went to and fro over this "
              "globe about their little affairs, serene in their assurance of their empire over matter."),
    dict(title="The Picture of Dorian Gray", authors=["Oscar Wilde"], year=1890, added=15, status="reading", percent=96, read_days=9,
         genres=["Gothic", "Classics"], collections=["Book club"], cover=("frame", "#1f3b2d", "#f3e7c9", "#c79a3b"), chapters=20,
         about="Dorian Gray wishes that his portrait would grow old in his place. It does, and it keeps the rest of the account as well.",
         text="The studio was filled with the rich odour of roses, and when the light summer wind stirred amidst the trees of the garden, "
              "there came through the open door the heavy scent of the lilac, or the more delicate perfume of the pink-flowering thorn. "
              "In the centre of the room, clamped to an upright easel, stood the full-length portrait of a young man of extraordinary "
              "personal beauty, and in front of it, some little distance away, was sitting the artist himself, Basil Hallward."),
    dict(title="Treasure Island", authors=["Robert Louis Stevenson"], year=1883, added=12, genres=["Adventure", "Children's"],
         cover=("waves", "#f0d9a8", "#23424a", "#c1573b"),
         about="An old sailor dies at the Admiral Benbow inn, leaving a sea-chest, an unpaid bill and a map. Jim Hawkins goes looking "
               "for the X with a ship's cook called Long John Silver.",
         chapters=["# Part One: The Old Buccaneer", "The Old Sea-Dog at the Admiral Benbow", "Black Dog Appears and Disappears", "The Black Spot",
                   "The Sea-Chest", "The Last of the Blind Man", "The Captain's Papers", "# Part Two: The Sea Cook", "I Go to Bristol",
                   "At the Sign of the Spy-Glass", "Powder and Arms", "The Voyage", "What I Heard in the Apple Barrel", "Council of War",
                   "# Part Three: My Shore Adventure", "How My Shore Adventure Began", "The First Blow", "The Man of the Island"],
         text="Squire Trelawney, Dr. Livesey, and the rest of these gentlemen having asked me to write down the whole particulars about "
              "Treasure Island, from the beginning to the end, keeping nothing back but the bearings of the island, and that only because "
              "there is still treasure not yet lifted, I take up my pen in the year of grace 17-- and go back to the time when my father "
              "kept the Admiral Benbow inn and the brown old seaman with the sabre cut first took up his lodging under our roof."),
    dict(title="Walden", authors=["Henry David Thoreau"], year=1854, added=10, status="reading", percent=54, read_days=14,
         genres=["Essays", "Nature"], cover=None,
         about="Two years, two months and two days in a cabin by a Massachusetts pond, with accounts of what the house cost and what "
               "the ants did.",
         chapters=["Economy", "Where I Lived, and What I Lived For", "Reading", "Sounds", "Solitude", "Visitors", "The Bean-Field",
                   "The Village", "The Ponds", "Baker Farm", "Higher Laws", "Brute Neighbors", "House-Warming", "Spring", "Conclusion"],
         text="When I wrote the following pages, or rather the bulk of them, I lived alone, in the woods, a mile from any neighbor, in a "
              "house which I had built myself, on the shore of Walden Pond, in Concord, Massachusetts, and earned my living by the labor "
              "of my hands only. I lived there two years and two months. At present I am a sojourner in civilized life again."),
    dict(title="Three Men in a Boat", authors=["Jerome K. Jerome"], year=1889, added=9, genres=["Humour"], chapters=19,
         cover=("waves", "#a9c4c9", "#22323a", "#e4b04a"),
         about="Three overworked men who have never done any work, and a dog called Montmorency, row up the Thames for their health.",
         text="There were four of us: George, and William Samuel Harris, and myself, and Montmorency. We were sitting in my room, smoking, "
              "and talking about how bad we were, bad from a medical point of view I mean, of course. We were all feeling seedy, and we "
              "were getting quite nervous about it."),
    dict(title="Anne of Green Gables", authors=["L. M. Montgomery"], year=1908, added=5, genres=["Children's", "Classics"],
         cover=("hills", "#cfe0d2", "#2b3f36", "#5c8a5a"),
         about="Matthew and Marilla Cuthbert send to the orphanage for a boy to help on the farm. What gets off the train is a "
               "red-haired girl who will not stop talking.",
         chapters=["Mrs. Rachel Lynde Is Surprised", "Matthew Cuthbert Is Surprised", "Marilla Cuthbert Is Surprised",
                   "Morning at Green Gables", "Anne's History", "Marilla Makes Up Her Mind", "Anne Says Her Prayers",
                   "Anne's Bringing-Up Is Begun", "Mrs. Rachel Lynde Is Properly Horrified", "Anne's Apology"],
         text="Mrs. Rachel Lynde lived just where the Avonlea main road dipped down into a little hollow, fringed with alders and ladies' "
              "eardrops and traversed by a brook that had its source away back in the woods of the old Cuthbert place."),
    dict(title="The Call of the Wild", authors=["Jack London"], year=1903, added=4, genres=["Adventure"],
         cover=("hills", "#dfe5ea", "#1f2933", "#5b7083"),
         about="Buck, a judge's dog from the Santa Clara Valley, is stolen and sold north to pull sledges in the Klondike.",
         chapters=["Into the Primitive", "The Law of Club and Fang", "The Dominant Primordial Beast", "Who Has Won to Mastership",
                   "The Toil of Trace and Trail", "For the Love of a Man", "The Sounding of the Call"],
         text="Buck did not read the newspapers, or he would have known that trouble was brewing, not alone for himself, but for every "
              "tide-water dog, strong of muscle and with warm, long hair, from Puget Sound to San Diego. Because men, groping in the "
              "Arctic darkness, had found a yellow metal, thousands of men were rushing into the Northland. These men wanted dogs, and "
              "the dogs they wanted were heavy dogs, with strong muscles by which to toil, and furry coats to protect them from the frost."),
    # ---- Edge cases ----
    dict(title="Beowulf", authors=[], year=None, added=35, genres=["Poetry"], cover=None, chapters=10,
         about=None,
         text="Lo, praise of the prowess of people-kings of spear-armed Danes, in days long sped, we have heard, and what honor the "
              "athelings won! Oft Scyld the Scefing from squadroned foes, from many a tribe, the mead-bench tore, awing the earls."),
    dict(title="The Life and Strange Surprizing Adventures of Robinson Crusoe, of York, Mariner: Who lived Eight and Twenty Years, all alone "
               "in an un-inhabited Island on the Coast of America, near the Mouth of the Great River of Oroonoque; Having been cast on "
               "Shore by Shipwreck, wherein all the Men perished but himself. With an Account how he was at last as strangely deliver'd "
               "by Pyrates",
         authors=["Daniel Defoe"], year=1719, added=0.6, genres=["Adventure", "Classics"], chapters=20,
         cover=("type", "#efe6d2", "#2a2622", "#8c5a2b"),
         about="Written by Himself.",
         text="I was born in the year 1632, in the city of York, of a good family, though not of that country, my father being a foreigner "
              "of Bremen, who settled first at Hull. He got a good estate by merchandise, and leaving off his trade, lived afterwards at "
              "York, from whence he had married my mother, whose relations were named Robinson, a very good family in that country."),
    dict(title="吾輩は猫である", authors=["夏目漱石"], year=1905, added=7, status="reading", percent=22, read_days=2, language="ja",
         genres=["Humour"], cover=("split", "#efe7d6", "#2b2b2b", "#a63d2f"), chapters=["一", "二", "三", "四", "五", "六", "七", "八"],
         about="中学教師の家に住みついた名のない猫が、主人とその友人たちを観察する。",
         text="吾輩は猫である。名前はまだ無い。どこで生れたかとんと見当がつかぬ。何でも薄暗いじめじめした所でニャーニャー泣いていた事だけは記憶している。"
              "吾輩はここで始めて人間というものを見た。しかもあとで聞くとそれは書生という人間中で一番獰悪な種族であったそうだ。"
              "この書生というのは時々我々を捕えて煮て食うという話である。しかしその当時は何という考もなかったから別段恐しいとも思わなかった。"),
    dict(title="Преступление и наказание", authors=["Фёдор Достоевский"], year=1866, added=6, language="ru", genres=["Classics"],
         cover=("type", "#5a5a50", "#f2ede1", "#c9a24d"),
         chapters=["# Часть первая", "I", "II", "III", "IV", "V", "# Часть вторая", "I", "II", "III", "IV"],
         about="Студент Раскольников убивает старуху-процентщицу, чтобы проверить свою теорию, и остаётся с ней наедине.",
         text="В начале июля, в чрезвычайно жаркое время, под вечер, один молодой человек вышел из своей каморки, которую нанимал от "
              "жильцов в С-м переулке, на улицу и медленно, как бы в нерешимости, отправился к К-ну мосту. Он благополучно избегнул "
              "встречи с своею хозяйкой на лестнице. Каморка его приходилась под самою кровлей высокого пятиэтажного дома и походила "
              "более на шкаф, чем на квартиру."),
]

# Real EPUBs from KOReader's test data, served when the submodule is checked out.
SAMPLES = [
    dict(file="juliet.epub", title="Romeo and Juliet", authors=["William Shakespeare"], year=1597, added=25, genres=["Drama"],
         about="Two households, both alike in dignity, in fair Verona, where we lay our scene.",
         cover=("split", "#6d2e46", "#f7ede2", "#d5b9b2")),
    dict(file="leaves.epub", title="Leaves of Grass", authors=["Walt Whitman"], year=1855, added=24, genres=["Poetry"],
         about="I celebrate myself, and sing myself, and what I assume you shall assume.",
         cover=("frame", "#3e5641", "#f1eee0", "#a9b88c")),
]

COLLECTIONS = ["Favourites", "Book club", "Winter reading", "Next year"]  # the last one stays empty

# Metadata search finds these as well as the library's own books.
CANDIDATES = [
    dict(title="Dorothy and the Wizard in Oz", authors=["L. Frank Baum"], year=1908, series=OZ, index="4", cover=("sun", "#33658a", "#fdf6e3", "#f6ae2d")),
    dict(title="The Road to Oz", authors=["L. Frank Baum"], year=1909, series=OZ, index="5", cover=("sun", "#9c528b", "#fdf6e3", "#f9dc5c")),
    dict(title="The Emerald City of Oz", authors=["L. Frank Baum"], year=1910, series=OZ, index="6", cover=("sun", "#1b7f5c", "#fdf6e3", "#ffe08a")),
    dict(title="Thuvia, Maid of Mars", authors=["Edgar Rice Burroughs"], year=1920, series=BARSOOM, index="4", cover=("orbit", "#5e3023", "#fbeedb", "#c08552")),
    dict(title="The Return of Sherlock Holmes", authors=["Arthur Conan Doyle"], year=1905, cover=("band", "#334155", "#f6efdf", "#d19c4c")),
    dict(title="The Valley of Fear", authors=["Arthur Conan Doyle"], year=1915, cover=("hills", "#2d2a32", "#f0ece0", "#7d6b57")),
    dict(title="Emma", authors=["Jane Austen"], year=1815, cover=("frame", "#c8d5b9", "#2f3e2e", "#8f6f4e")),
    dict(title="Sense and Sensibility", authors=["Jane Austen"], year=1811, cover=("frame", "#d9c6d3", "#3b2c38", "#8a5a78")),
    dict(title="Middlemarch", authors=["George Eliot"], year=1871, cover=("arch", "#56494c", "#f4ecdf", "#b9935a")),
    dict(title="The Secret Garden", authors=["Frances Hodgson Burnett"], year=1911, cover=("arch", "#3f6b4f", "#f7f1e1", "#e3a6a1")),
    dict(title="The Island of Doctor Moreau", authors=["H. G. Wells"], year=1896, cover=("waves", "#c9d6b8", "#26352b", "#b5563c")),
    dict(title="The Invisible Man", authors=["H. G. Wells"], year=1897, cover=None),
    dict(title="Kidnapped", authors=["Robert Louis Stevenson"], year=1886, cover=("hills", "#e3d5b8", "#2f3a35", "#7a8f5a")),
    dict(title="Little Women", authors=["Louisa May Alcott"], year=1868, cover=("checks", "#f2e6dc", "#5a3a3a", "#c98b8b")),
    dict(title="Les Misérables", authors=["Victor Hugo"], year=1862, language="fr", cover=None),
    dict(title="Les Misérables", authors=["Victor Hugo"], year=1887, language="English", cover=None),
    dict(title="War and Peace", authors=["Leo Tolstoy"], year=1869, cover=("type", "#33415c", "#f1ede2", "#c5a45b")),
]

# (title, status, asked days ago, last change days ago, note from the reader, the approver, or a status reason)
REQUESTS = [
    ("The Road to Oz", "pending", 0.1, 0.1, None),
    ("Middlemarch", "pending", 1.5, 1.5, "An edition with notes, if you can find one."),
    ("The Return of Sherlock Holmes", "approved", 2, 1, None),
    ("Thuvia, Maid of Mars", "downloading", 3, 0.2, None),
    ("Emma", "needs_review", 4, 3.5, None),
    ("The War of the Worlds", "available", 5, 0.2, None),
    ("Ozma of Oz", "available", 6, 1, None),
    ("The Hound of the Baskervilles", "available", 8, 2, None),
    ("Little Women", "rejected", 9, 8, "We already have this one in the family library, ask me for the link."),
    ("War and Peace", "rejected", 14, 13, "Which translation would you like? Please ask again with a note."),
    ("The Invisible Man", "failed", 16, 15, "All 3 releases were tried"),
    ("Kidnapped", "cancelled", 20, 19, None),
]

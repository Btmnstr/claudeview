port module Main exposing (main)

{-| The ClaudeView viewer.

It knows almost nothing: on every SSE ping it re-fetches `/content` (the list of
tabs, already rendered to HTML by the server, plus the directories being watched)
and shows the tab the server marks as focused — the most recently modified one, or
the full document that one rounds off (see PAIRING).
Clicking a tab pins it until the next content change.

Tabs are named `<repo>~<branch>~<doc>`, so the viewer folds them into one
split-button per **repo**: the button jumps to that repo's newest document, and a
dropdown reaches the rest. The first `~`-segment is the group key, matched
case-insensitively; the branch moves into the dropdown labels (shown only when a
repo spans more than one). A name with no `~` falls back to the older rule (the
segment before the first `-`) so pre-`~` tabs still group.

A slim header shows the document on screen and whether the live connection is up;
what the server is watching is that connection's tooltip.

-}

import Browser
import Dict
import Html exposing (Html, a, button, div, node, span, text)
import Html.Attributes exposing (attribute, class, classList, href, property, title)
import Html.Events exposing (onClick)
import Http
import Json.Decode as D
import Json.Encode as E
import Set exposing (Set)
import Task
import Time
import Url



-- PORTS


port sseMessage : (String -> msg) -> Sub msg


port sseStatus : (Bool -> msg) -> Sub msg


port setTheme : String -> Cmd msg


{-| Remember the starred documents in this browser, so they outlive the page.
-}
port saveStars : List String -> Cmd msg


{-| Raised when another window of this browser saved its stars. Adopting them keeps
the windows from overwriting each other's.
-}
port starsChanged : (List String -> msg) -> Sub msg


{-| Raised when a refresh brought genuinely new or updated documents, so the page
can mark the browser tab if it is currently hidden. Distinct from the in-page dot:
this is about the whole window being in the background, so it ignores focus and pin.
-}
port notifyUpdate : () -> Cmd msg


{-| The `raw-html` element reports whether its scroll sits at the top, so the
model can auto-pin the moment you scroll away and unpin when you return.
-}
port scrollState : (Bool -> msg) -> Sub msg



-- MODEL


type alias Tab =
    { name : String, path : String, html : String, mtime : Int }


{-| How the reading pane decides to hold still on a content change. `FollowScroll`
is the default: unpinned at the top, auto-pinned once you scroll away. A click
takes manual control (`Pinned`/`Unpinned`) that sticks until you open another doc.
-}
type Pin
    = FollowScroll
    | Pinned
    | Unpinned


{-| What a deletion covers. The first click only arms it; the second carries it out.
-}
type Removal
    = OldDocs
    | WholeGroup String -- by group key


type alias Model =
    { tabs : List Tab
    , focus : Maybe String
    , watching : List String
    , connected : Bool
    , theme : String
    , openGroup : Maybe String -- the group whose dropdown is open, if any
    , now : Int -- POSIX seconds, so the dropdown can say "2h ago"
    , pin : Pin -- how the pane holds still: follow scroll, or a manual hold
    , atTop : Bool -- the reading pane is scrolled to the top
    , alerts : Set String -- group keys that gained new content while pinned
    , starred : Set String -- tab names manually marked as reference documents
    , armed : Maybe Removal -- the deletion awaiting its confirming second click, if any
    , loaded : Bool -- a first snapshot is in hand; gates the initial load from marking the tab
    }


{-| What the page knows before Elm starts: the theme JS resolved before first paint
("light" or "dark") and the documents starred on earlier visits.
-}
type alias Flags =
    { theme : String, starred : List String }


{-| The starting state, with the saved theme and stars in place.
Nothing is fetched here: the server pings as soon as the event stream connects.
-}
init : Flags -> ( Model, Cmd Msg )
init { theme, starred } =
    ( { tabs = [], focus = Nothing, watching = [], connected = False, theme = theme, openGroup = Nothing, now = 0, pin = FollowScroll, atTop = True, alerts = Set.empty, starred = Set.fromList starred, armed = Nothing, loaded = False }
    , Task.perform Tick Time.now
    )


{-| Pinned means the view holds still on a content change. A manual hold wins
outright; otherwise we follow the scroll — pinned once you leave the top, so new
output never yanks away what you read.
-}
isPinned : Model -> Bool
isPinned model =
    case model.pin of
        Pinned ->
            True

        Unpinned ->
            False

        FollowScroll ->
            not model.atTop



-- UPDATE


type alias Content =
    { tabs : List Tab, focus : Maybe String, watching : List String }


type Msg
    = Ping String
    | Status Bool
    | GotContent (Result Http.Error Content)
    | Focus String
    | ToggleGroup String
    | CloseMenu
    | Tick Time.Posix
    | ToggleTheme
    | TogglePin
    | ToggleStar String
    | StarsChanged (List String)
    | ArmRemoval Removal
    | ConfirmRemoval
    | CancelRemoval
    | GotRemoved (Result Http.Error ())
    | Scrolled Bool


update : Msg -> Model -> ( Model, Cmd Msg )
update msg model =
    case msg of
        Ping _ ->
            ( model, fetchContent )

        Status connected ->
            ( { model | connected = connected }, Cmd.none )

        GotContent (Ok content) ->
            let
                updated =
                    if focusIsGone model content then
                        adoptFocus { model | pin = FollowScroll, atTop = True } content

                    else if isPinned model || not (hasFreshContent model content) then
                        holdInPlace model content

                    else
                        adoptFocus model content
            in
            -- Mark the browser tab on a real change, but never for the first
            -- snapshot — that is the page establishing its baseline, not news.
            -- A content change may shift what would be deleted, so it disarms a
            -- removal rather than let it take more than the count on its button.
            ( { updated
                | loaded = True
                , armed =
                    if content.tabs == model.tabs then
                        model.armed

                    else
                        Nothing
              }
            , if model.loaded && hasFreshContent model content then
                notifyUpdate ()

              else
                Cmd.none
            )

        GotContent (Err _) ->
            ( model, Cmd.none )

        Focus name ->
            -- Selecting a document starts unpinned-at-top, closes the menu, and
            -- clears this group's dot (the newest doc is the one it flagged).
            ( { model | focus = Just name, openGroup = Nothing, pin = FollowScroll, atTop = True, alerts = clearAlert (Just name) model.alerts, armed = Nothing }, Cmd.none )

        ToggleGroup key ->
            ( { model | openGroup = toggleOpen key model.openGroup, armed = Nothing }, Cmd.none )

        CloseMenu ->
            ( { model | openGroup = Nothing, armed = Nothing }, Cmd.none )

        Tick posix ->
            ( { model | now = Time.posixToMillis posix // 1000 }, Cmd.none )

        ToggleTheme ->
            let
                next =
                    if model.theme == "dark" then
                        "light"

                    else
                        "dark"
            in
            ( { model | theme = next, armed = Nothing }, setTheme next )

        TogglePin ->
            -- Take manual control of the *effective* state, so a click while
            -- scrolled can force unpinned — not just add a pin on top of the
            -- scroll. The choice sticks until another document is opened.
            ( { model
                | pin =
                    if isPinned model then
                        Unpinned

                    else
                        Pinned
              }
            , Cmd.none
            )

        ToggleStar name ->
            -- A manual, sticky mark on a single document; unlike the pin it never
            -- moves on its own. Toggles membership in the starred set. A star whose
            -- document is missing is kept: the directory may only be unmounted, and
            -- the document would come back unprotected from a removal.
            let
                starred =
                    toggleMember name model.starred
            in
            ( { model | starred = starred, armed = Nothing }, saveStars (Set.toList starred) )

        StarsChanged names ->
            -- Stars decide what would be deleted, so a change to them disarms.
            ( { model | starred = Set.fromList names, armed = Nothing }, Cmd.none )

        ArmRemoval removal ->
            ( { model | armed = Just removal }, Cmd.none )

        ConfirmRemoval ->
            -- The server removes the files and pings every viewer.
            ( { model | openGroup = Nothing, armed = Nothing }
            , model.armed
                |> Maybe.map (doomedDocs model >> deleteDocs)
                |> Maybe.withDefault Cmd.none
            )

        CancelRemoval ->
            ( { model | armed = Nothing }, Cmd.none )

        GotRemoved _ ->
            -- Nothing to do: the server drops the deleted documents before it
            -- answers, and that raises a ping like any other change.
            ( model, Cmd.none )

        Scrolled top ->
            ( { model | atTop = top }, Cmd.none )


{-| A content refresh while pinned, or one that brought nothing new: hold our focus
and scroll, but take the tab list and dot any group that gained content behind the
pin.
-}
holdInPlace : Model -> Content -> Model
holdInPlace model content =
    { model | tabs = content.tabs, watching = content.watching, alerts = markAlerts model content }


{-| A refresh with new content while unpinned, or one without the document on
screen: adopt the server's focus (newest-modified), or the full document it
accompanies, and clear that group's dot.
-}
adoptFocus : Model -> Content -> Model
adoptFocus model content =
    { model
        | tabs = content.tabs
        , focus = Maybe.map (leadingDoc content.tabs) content.focus
        , watching = content.watching
        , alerts = clearAlert content.focus model.alerts
    }


{-| Is there nothing left to hold on to — the document on screen was deleted, or
none was chosen yet?
-}
focusIsGone : Model -> Content -> Bool
focusIsGone model content =
    not (List.any (\t -> Just t.name == model.focus) content.tabs)


{-| The tabs in `new` that changed since `prev` — genuinely new, or the same name
at a bumped mtime. The single basis for both "did anything change?" and "which
groups changed?", so the notion of freshness lives in exactly one place.
-}
freshTabs : List Tab -> List Tab -> List Tab
freshTabs prev new =
    let
        mtimes =
            Dict.fromList (List.map (\t -> ( t.name, t.mtime )) prev)
    in
    List.filter (\t -> Dict.get t.name mtimes /= Just t.mtime) new


{-| Fold the groups that gained content since our last snapshot into the alert
set: a fresh tab that is not the doc on screen. Fresh content only gets here while
pinned, so the first load never raises a dot.
-}
markAlerts : Model -> Content -> Set String
markAlerts model content =
    freshTabs model.tabs content.tabs
        |> List.filter (\t -> Just t.name /= model.focus)
        |> List.map (.name >> groupKey)
        |> List.foldl Set.insert model.alerts


{-| Did this refresh bring content we did not have before — a new document or a
bumped mtime? Compared against our last snapshot across all tabs; focus and pin
are irrelevant here, the question is only whether anything changed while the
window may have been in the background.
-}
hasFreshContent : Model -> Content -> Bool
hasFreshContent model content =
    not (List.isEmpty (freshTabs model.tabs content.tabs))


{-| Drop the dot for the group a focused document belongs to — it has been seen.
-}
clearAlert : Maybe String -> Set String -> Set String
clearAlert focus alerts =
    case focus of
        Just name ->
            Set.remove (groupKey name) alerts

        Nothing ->
            alerts


toggleOpen : String -> Maybe String -> Maybe String
toggleOpen key open =
    if open == Just key then
        Nothing

    else
        Just key


{-| Flip a value's membership in a set — in if it was out, out if it was in.
-}
toggleMember : comparable -> Set comparable -> Set comparable
toggleMember x set =
    if Set.member x set then
        Set.remove x set

    else
        Set.insert x set


fetchContent : Cmd Msg
fetchContent =
    Http.get { url = "/content", expect = Http.expectJson GotContent decoder }


{-| Ask the server to delete the given documents. The response carries nothing we
need — the ping that follows shows the result.
-}
deleteDocs : List String -> Cmd Msg
deleteDocs names =
    Http.post
        { url = "/delete"
        , body =
            Http.jsonBody
                (E.object [ ( "delete", E.list E.string names ) ])
        , expect = Http.expectWhatever GotRemoved
        }


decoder : D.Decoder Content
decoder =
    D.map3 Content
        (D.field "tabs" (D.list tabDecoder))
        (D.field "focus" (D.nullable D.string))
        (D.maybe (D.field "watching" (D.list D.string)) |> D.map (Maybe.withDefault []))


tabDecoder : D.Decoder Tab
tabDecoder =
    D.map4 Tab
        (D.field "name" D.string)
        (D.field "path" D.string)
        (D.field "html" D.string)
        (D.field "mtime" D.int)



-- GROUPING


type alias Group =
    { key : String -- lowercased repo — identity and active-matching
    , label : String -- display form (the repo), original case
    , tabs : List Tab -- newest-first
    }


{-| Split a tab name into its segments on the grammar's delimiter: `~` for current
names (`repo~branch~doc`), the legacy `-` for names written before it. Every
name-part function shares this, so the two grammars stay in lockstep.
-}
splitName : String -> List String
splitName name =
    String.split
        (if String.contains "~" name then
            "~"

         else
            "-"
        )
        name


last : List a -> Maybe a
last =
    List.reverse >> List.head


{-| The group a tab belongs to: the first segment — the repo. Every branch of a
repo folds into one group; the branch moves into the document label instead.
-}
sessionPart : String -> String
sessionPart name =
    splitName name |> List.head |> Maybe.withDefault name


{-| The document type: the last segment (`plan`, `summary`, `nuc-setup`). A legacy
multi-hyphen name keeps only its final word — those are retired by the `~` grammar.
-}
docPart : String -> String
docPart name =
    splitName name |> last |> Maybe.withDefault name


{-| The branch a tab belongs to, or `""` when there is none to show. A branch
exists only in the current grammar — exactly three `~`-segments, `repo~branch~doc` —
so this splits on `~` directly rather than pretend a legacy hyphen-name has one.
-}
branchPart : String -> String
branchPart name =
    case String.split "~" name of
        [ _, branch, _ ] ->
            branch

        _ ->
            ""


{-| The document part as a title to read, `nuc-setup` as "Nuc setup". Unlike `docPart`
it keeps every word of a legacy name after its group.
-}
readableTitle : String -> String
readableTitle name =
    splitName name
        |> List.drop (List.length (originParts name))
        |> String.join " "
        |> String.replace "-" " "
        |> String.replace "_" " "
        |> capitalize


{-| What a document belongs to: its repo and branch. They are identifiers, so they
are shown exactly as they are.
-}
originParts : String -> List String
originParts name =
    let
        parts =
            splitName name

        beforeDocument =
            List.length parts - 1
    in
    if String.contains "~" name then
        List.take beforeDocument parts

    else
        -- A legacy name marks only where its group ends.
        List.take (min 1 beforeDocument) parts


capitalize : String -> String
capitalize words =
    String.toUpper (String.left 1 words) ++ String.dropLeft 1 words


{-| The grouping identity: the session part, lowercased so one project written in
different cases (`simnavlog` vs `SimNavLog`) folds into a single group.
-}
groupKey : String -> String
groupKey name =
    String.toLower (sessionPart name)


{-| The reserved group key whose tab shows the live plan-mode document.
-}
livePlanKey : String
livePlanKey =
    "plan"


{-| Whether a group holds documents from more than one branch — the cue to prefix
each dropdown entry with its branch.
-}
groupSpansMultipleBranches : Group -> Bool
groupSpansMultipleBranches group =
    let
        branches =
            group.tabs
                |> List.map (.name >> branchPart)
                |> List.filter (\b -> b /= "")
                |> unique
    in
    List.length branches > 1


{-| Where a group's primary button jumps to: its newest document, or the full
document that one accompanies.
-}
newestDocName : Group -> String
newestDocName group =
    group.tabs
        |> List.head
        |> Maybe.map (.name >> leadingDoc group.tabs)
        |> Maybe.withDefault group.key


{-| Fold the flat tab list into alphabetical groups (a `Dict` orders its keys),
each group's documents sorted newest-first so the head is the one to jump to. The
label is taken from the newest member, so a group reads in whatever case wrote
most recently.
-}
toGroups : List Tab -> List Group
toGroups tabs =
    tabs
        |> List.foldl
            (\t -> Dict.update (groupKey t.name) (\members -> Just (t :: Maybe.withDefault [] members)))
            Dict.empty
        |> Dict.toList
        |> List.map
            (\( key, members ) ->
                let
                    sorted =
                        List.sortBy (\t -> negate t.mtime) members

                    label =
                        sorted |> List.head |> Maybe.map (.name >> sessionPart) |> Maybe.withDefault key
                in
                { key = key, label = label, tabs = sorted }
            )



-- PAIRING


{-| How soon after its full document a closing message must come to belong to it.
A turn that writes both does so within seconds; a later turn's message stands alone.
-}
pairingSeconds : Int
pairingSeconds =
    60


{-| The branch position of a document named by its topic, `repo~research~topic`.
-}
researchPart : String
researchPart =
    "research"


{-| How much of a turn's result a document carries. `reply` is the hook's copy of the
closing message, `summary` a short account Claude wrote; anything else is a full
document.
-}
weight : Tab -> Int
weight tab =
    case docPart tab.name of
        "reply" ->
            0

        "summary" ->
            1

        _ ->
            2


{-| Was `closing` written to round off `full`? The hook files its message under the
branch even when the session wrote research, so research pairs across branches.
-}
accompanies : Tab -> Tab -> Bool
accompanies full closing =
    let
        sameWork =
            List.member (branchPart full.name) [ branchPart closing.name, researchPart ]

        delay =
            closing.mtime - full.mtime
    in
    (weight full > weight closing)
        && (groupKey full.name == groupKey closing.name)
        && sameWork
        && (delay >= 0 && delay <= pairingSeconds)


{-| The document a closing message accompanies: the weightiest, then the newest.
-}
fullDocOf : List Tab -> Tab -> Maybe Tab
fullDocOf tabs closing =
    tabs
        |> List.filter (\full -> accompanies full closing)
        |> List.sortBy (\full -> ( weight full, full.mtime ))
        |> last


{-| The closing messages that lead back to this document.
-}
closingDocsOf : List Tab -> Tab -> List Tab
closingDocsOf tabs full =
    List.filter
        (\tab -> Maybe.map .name (fullDocOf tabs tab) == Just full.name)
        tabs


{-| The document to show for `name`: the full one it accompanies, else itself.
-}
leadingDoc : List Tab -> String -> String
leadingDoc tabs name =
    tabNamed name tabs
        |> Maybe.andThen (fullDocOf tabs)
        |> Maybe.map .name
        |> Maybe.withDefault name


tabNamed : String -> List Tab -> Maybe Tab
tabNamed name tabs =
    tabs |> List.filter (\tab -> tab.name == name) |> List.head



-- REMOVING


{-| How many documents a tab-group keeps when "Clear old" prunes it.
-}
keepPerGroup : Int
keepPerGroup =
    10


{-| The documents a removal would delete, by name: never a starred one, nor the live
plan, which belongs to Claude Code.
-}
doomedDocs : Model -> Removal -> List String
doomedDocs model removal =
    case removal of
        OldDocs ->
            staleDocs keepPerGroup model.starred (toGroups model.tabs)

        WholeGroup key ->
            if key == livePlanKey then
                []

            else
                model.tabs
                    |> List.map .name
                    |> List.filter (\name -> groupKey name == key && not (Set.member name model.starred))


{-| The documents a cull removes: per group, keep every starred document and the
newest unstarred up to `keep` in total, and return the rest by name. Starred docs
are never stale, so an old reference survives a cull of newer, disposable output.
When a group holds `keep` or more starred docs, they are all kept and every
unstarred one is stale.
-}
staleDocs : Int -> Set String -> List Group -> List String
staleDocs keep starred groups =
    List.concatMap (staleInGroup keep starred) groups


staleInGroup : Int -> Set String -> Group -> List String
staleInGroup keep starred group =
    let
        ( starredTabs, unstarred ) =
            List.partition (\t -> Set.member t.name starred) group.tabs

        keptUnstarred =
            max 0 (keep - List.length starredTabs)
    in
    -- `group.tabs` is newest-first, and `partition` preserves that order, so
    -- dropping the newest `keptUnstarred` leaves exactly the stale remainder.
    unstarred |> List.drop keptUnstarred |> List.map .name


relative : Int -> Int -> String
relative now mtime =
    let
        secs =
            max 0 (now - mtime)
    in
    if secs < 60 then
        "just now"

    else if secs < 3600 then
        String.fromInt (secs // 60) ++ "m ago"

    else if secs < 86400 then
        String.fromInt (secs // 3600) ++ "h ago"

    else
        String.fromInt (secs // 86400) ++ "d ago"



-- VIEW


view : Model -> Html Msg
view model =
    div [ class "app" ]
        [ header model
        , backdrop model.openGroup
        , div [ class "tabs" ] (List.map (groupView model) (toGroups model.tabs))
        , companionBar model
        , contentPane model
        ]


header : Model -> Html Msg
header model =
    div [ class "header" ]
        [ span [ class "brand" ] [ text "ClaudeView" ]
        , div [ class "doc-heading" ]
            (focusedTab model |> Maybe.map docHeading |> Maybe.withDefault [])
        , div [ class "controls" ]
            [ span
                [ classList [ ( "status", True ), ( "live", model.connected ) ]
                , title (watchingLabel model.watching)
                ]
                [ text (statusLabel model.connected) ]
            , clearButton model
            , button [ class "theme-toggle", onClick ToggleTheme ]
                [ text (themeToggleLabel model.theme) ]
            ]
        ]


{-| The document on screen: its title, above the group and branch it belongs to.
-}
docHeading : Tab -> List (Html Msg)
docHeading tab =
    [ div [ class "doc-title" ]
        [ span [ class "title" ] [ text (readableTitle tab.name) ]
        , copyButton tab.path
        ]
    , div [ class "origin" ] [ text (String.join " · " (originParts tab.name)) ]
    ]


{-| Copies the path of the document's file. `<copy-button>` is a custom element (see
viewer.js): it does the copying, and shows for a moment how that went.
-}
copyButton : String -> Html Msg
copyButton path =
    node "copy-button"
        [ property "text" (E.string path) ]
        [ button [ class "copy", title ("Copy " ++ path) ] [] ]


{-| "Clear old" prunes every group at once. It hides entirely when there is nothing
to clear.
-}
clearButton : Model -> Html Msg
clearButton model =
    case List.length (doomedDocs model OldDocs) of
        0 ->
            text ""

        count ->
            if model.armed == Just OldDocs then
                confirmButtons count

            else
                button
                    [ class "clear-old"
                    , title "Prune each group to its newest documents (starred kept, files deleted)."
                    , onClick (ArmRemoval OldDocs)
                    ]
                    [ text "Clear old" ]


{-| What an armed removal shows in place of its button, so an irreversible delete
needs a deliberate second click: a red confirm half with the number of documents
that will go, and a yellow Cancel half, the way out, right beside it.
-}
confirmButtons : Int -> Html Msg
confirmButtons count =
    span [ class "confirm" ]
        [ button [ class "confirm-delete", onClick ConfirmRemoval ]
            [ text ("Delete " ++ String.fromInt count) ]
        , button [ class "confirm-cancel", onClick CancelRemoval ]
            [ text "Cancel" ]
        ]


watchingLabel : List String -> String
watchingLabel dirs =
    case dirs of
        [] ->
            "Watching: (unknown)"

        _ ->
            "Watching: " ++ String.join ", " dirs


statusLabel : Bool -> String
statusLabel connected =
    if connected then
        "live"

    else
        "offline"


themeToggleLabel : String -> String
themeToggleLabel theme =
    if theme == "dark" then
        "☀ light"

    else
        "☾ dark"


{-| A group is a split-button: the label jumps to the newest document, the caret
opens a dropdown of them all. The caret and menu appear only when there is more than
one document to choose between, or something to remove.
-}
groupView : Model -> Group -> Html Msg
groupView model group =
    let
        isActive =
            Maybe.map groupKey model.focus == Just group.key

        hasMenu =
            List.length group.tabs > 1 || not (List.isEmpty (doomedDocs model (WholeGroup group.key)))

        live =
            group.key == livePlanKey

        label =
            if live then
                "plan (live)"

            else
                group.label
    in
    div [ class "tab-group" ]
        [ button
            [ classList [ ( "tab", True ), ( "active", isActive ), ( "live-plan", live ) ]
            , onClick (Focus (newestDocName group))
            ]
            [ text label
            , viewIf (Set.member group.key model.alerts) (span [ class "dot" ] [])
            ]
        , viewIf hasMenu (caretButton group.key)
        , viewIf (hasMenu && model.openGroup == Just group.key) (groupMenu model group)
        ]


{-| The caret that opens a group's dropdown of documents.
-}
caretButton : String -> Html Msg
caretButton key =
    button [ class "tab-caret", onClick (ToggleGroup key) ] [ text "▾" ]


{-| The dropdown listing a group's documents newest-first, with the way to remove
them all below. `<group-menu>` is a custom element (see viewer.js) that keeps itself
inside the window, which takes measurements Elm's view cannot make.
-}
groupMenu : Model -> Group -> Html Msg
groupMenu model group =
    let
        showBranch =
            groupSpansMultipleBranches group
    in
    node "group-menu"
        [ class "tab-menu" ]
        [ div [ class "tab-menu-list" ]
            (List.map (menuItem model.now model.starred showBranch) group.tabs)
        , groupRemoval model group
        ]


{-| "Remove group" deletes every document of a group but the starred ones. Like
"Clear old" it hides when nothing would go.
-}
groupRemoval : Model -> Group -> Html Msg
groupRemoval model group =
    let
        removal =
            WholeGroup group.key

        doomed =
            List.length (doomedDocs model removal)

        kept =
            List.length group.tabs - doomed
    in
    viewIf (doomed > 0)
        (div [ class "tab-menu-removal" ]
            (if model.armed == Just removal then
                [ viewIf (kept > 0)
                    (span [ class "kept" ]
                        [ text (String.fromInt kept ++ " ")
                        , span [ class "star-mark" ] [ text "★" ]
                        , text " kept"
                        ]
                    )
                , confirmButtons doomed
                ]

             else
                [ button
                    [ class "remove-group"
                    , title "Delete this group's files (starred kept)."
                    , onClick (ArmRemoval removal)
                    ]
                    [ text "Remove group" ]
                ]
            )
        )


{-| A dropdown entry: the document type, prefixed with its branch only when the
group actually spans more than one branch (so single-branch repos stay uncluttered).
A leading star marks a document the reader flagged as a reference.
-}
menuItem : Int -> Set String -> Bool -> Tab -> Html Msg
menuItem now starred showBranch tab =
    let
        entry =
            if showBranch && branchPart tab.name /= "" then
                branchPart tab.name ++ " / " ++ docPart tab.name

            else
                docPart tab.name
    in
    button [ class "tab-menu-item", onClick (Focus tab.name) ]
        [ span [ class "doc" ]
            [ viewIf (Set.member tab.name starred) (span [ class "star-mark" ] [ text "★" ])
            , text entry
            ]
        , span [ class "ago" ] [ text (relative now tab.mtime) ]
        ]


{-| The distinct elements of a list, order preserved.
-}
unique : List a -> List a
unique =
    List.foldr
        (\x acc ->
            if List.member x acc then
                acc

            else
                x :: acc
        )
        []


{-| Render `el` only when `cond` holds, otherwise nothing — the declarative form
of the repeated `if cond then el else text ""`.
-}
viewIf : Bool -> Html msg -> Html msg
viewIf cond el =
    if cond then
        el

    else
        text ""


{-| An invisible full-window layer under any open menu: a click anywhere off the
menu lands here and closes it.
-}
backdrop : Maybe String -> Html Msg
backdrop open =
    viewIf (open /= Nothing) (div [ class "menu-backdrop", onClick CloseMenu ] [])


{-| The way between a full document and the closing message that goes with it. It sits
outside the content pane, clear of the pin and star. With nothing to link it is still
an (empty) node: were it to come and go, the `raw-html` element after it could be
rebuilt and lose the scroll positions it remembers.
-}
companionBar : Model -> Html Msg
companionBar model =
    case focusedTab model of
        Nothing ->
            text ""

        Just tab ->
            case ( fullDocOf model.tabs tab, closingDocsOf model.tabs tab ) of
                ( Just full, _ ) ->
                    companionLinks model.now "← Full document:" [ full ]

                ( Nothing, [] ) ->
                    text ""

                ( Nothing, closing ) ->
                    companionLinks model.now "Summary:" closing


companionLinks : Int -> String -> List Tab -> Html Msg
companionLinks now label tabs =
    let
        link tab =
            button [ class "companion-link", onClick (Focus tab.name) ]
                [ text (docPart tab.name)
                , span [ class "ago" ] [ text (relative now tab.mtime) ]
                ]
    in
    div [ class "companion" ] (span [] [ text label ] :: List.map link tabs)


focusedTab : Model -> Maybe Tab
focusedTab model =
    Maybe.andThen (\name -> tabNamed name model.tabs) model.focus


contentPane : Model -> Html Msg
contentPane model =
    case focusedTab model of
        Just tab ->
            -- The pin sits fixed over the top-left of the scrolling body, so it
            -- rides in a positioned wrapper rather than inside `raw-html` itself.
            -- `<raw-html>` is a custom element (see viewer.js) that renders the
            -- server-produced HTML string, keeping this Elm code free of markdown.
            -- `docName` names the document so the element can remember its scroll.
            div [ class "content-pane" ]
                [ pinButton model
                , starButton (Set.member tab.name model.starred) tab.name
                , downloadButton tab.name
                , node "raw-html"
                    [ class "content"
                    , property "docName" (E.string tab.name)
                    , property "content" (E.string tab.html)
                    ]
                    []
                ]

        Nothing ->
            div [ class "content empty" ]
                [ text (emptyMessage model.watching) ]


{-| The pin toggle, fixed to the body's top-left. Bright when the view is held,
faint otherwise; the tooltip explains both how it got there and how to change it.
-}
pinButton : Model -> Html Msg
pinButton model =
    button
        [ classList [ ( "pin", True ), ( "pinned", isPinned model ) ]
        , onClick TogglePin
        , title
            (if isPinned model then
                "Pinned — new documents won't steal the view. Click to unpin."

             else
                "Unpinned. Click to pin, or scroll down to pin automatically."
            )
        ]
        [ text "📌" ]


{-| The star toggle, sitting just below the pin. A purely manual mark: bright when
this document is starred, faint otherwise. Starred documents carry a star in the
dropdown, so a design doc or plan stays easy to find among churnier output.
-}
starButton : Bool -> String -> Html Msg
starButton starred name =
    button
        [ classList [ ( "star", True ), ( "starred", starred ) ]
        , onClick (ToggleStar name)
        , title
            (if starred then
                "Starred as a reference document. Click to unstar."

             else
                "Star this document to flag it as a reference in the dropdown."
            )
        ]
        [ text "⭐" ]


{-| The download control, fixed to the body's top-right — mirroring the pin and
star on the left so it reads as "about this document". A plain anchor to the
server's `/download/<name>` route: the same-origin `download` attribute names
the saved file, and the server streams the raw Markdown from disk.
-}
downloadButton : String -> Html Msg
downloadButton name =
    a
        [ class "download"
        , href ("/download/" ++ Url.percentEncode name)
        , attribute "download" (name ++ ".md")
        , title "Download this document as Markdown"
        ]
        [ text "⬇" ]


emptyMessage : List String -> String
emptyMessage dirs =
    case dirs of
        [] ->
            "Waiting for content…"

        _ ->
            "No tabs yet. Drop a .md file into " ++ String.join " or " dirs ++ ", or run a plan."



-- MAIN


subscriptions : Model -> Sub Msg
subscriptions _ =
    Sub.batch
        [ sseMessage Ping
        , sseStatus Status
        , scrollState Scrolled
        , starsChanged StarsChanged
        , Time.every 60000 Tick
        ]


main : Program Flags Model Msg
main =
    Browser.element
        { init = init
        , update = update
        , view = view
        , subscriptions = subscriptions
        }

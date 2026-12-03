// The buttons a sidebar tab row shows under the pointer: a regular tab's close button, and a pinned tab's unload button while it has its page and its delete button always, after the back button while the tab is off its saved site.
import Testing
@testable import Browsing

struct TabRowHoverButtonTests {
    @Test func aRegularTabShowsItsCloseButton() {
        #expect(TabRowHoverButton.buttons(isPinned: false, isLoaded: true, isOffSavedSite: false) == [.close])
        #expect(TabRowHoverButton.buttons(isPinned: false, isLoaded: false, isOffSavedSite: false) == [.close])
    }

    @Test func aPinnedTabShowsUnloadWhileLoadedAndDeleteAlways() {
        #expect(TabRowHoverButton.buttons(isPinned: true, isLoaded: true, isOffSavedSite: false) == [.unload, .delete])
        #expect(TabRowHoverButton.buttons(isPinned: true, isLoaded: false, isOffSavedSite: false) == [.delete])
    }

    @Test func theBackButtonComesFirstOffTheSavedSite() {
        #expect(TabRowHoverButton.buttons(isPinned: true, isLoaded: true, isOffSavedSite: true) == [.goBackToSavedPage, .unload, .delete])
    }
}

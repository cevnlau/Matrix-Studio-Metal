import AppKit

extension Studio {
    // Called only after the window has accepted a close. An ordered-out
    // training window stays alive and retains its menu-bar controls.
    func disposeWorkspace(){
        guard let window,window.contentView===root else{return}
        projectChanges.closed=true
        editPipeline.cancel()
        didChooseProject=nil
        modelModeChanged=nil
        modeItems.removeAll()
        root.validation?.detach()
        inspecting?.close()
        inspecting=nil
        stop(persist:false)
        sd?.dispose();sd=nil
        assistant.dispose()
        canvas.stopGroupMotion()
        root.notice.dismiss()
        trainingStatus?.stop()
        resources.stop()
        viewer.close()
        vocabularyWindow?.close()
        pendingInspector?.close()
        lossWindow?.close()
        lossWindow?.contentView=nil
        // AppKit can retain a closing window through its animation. Detach
        // views with unowned Studio references while the owner is still live.
        window.makeFirstResponder(nil)
        window.contentView=nil
    }
}

//
//  SelectTeamViewController.swift
//  AltStore
//
//  Created by Megarushing on 4/26/21.
//  Copyright © 2021 Riley Testut. All rights reserved.
//

@preconcurrency import UIKit
import SideSign

final class SelectTeamViewController: UITableViewController
{
    public var teams: [ALTTeam]?
    public var completionHandler: ((Result<ALTTeam, Swift.Error>)  -> Void)?
    
    private var prototypeHeaderFooterView: SettingsHeaderFooterView!
    private var didComplete = false

    override func viewDidLoad() {
        super.viewDidLoad()
        // KazuSign: without a cancel button, going back left the
        // sign-in operation waiting forever. Hide Back and provide an
        // explicit cancel that completes the flow.
        self.navigationItem.hidesBackButton = true
        self.navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: "キャンセル",
            style: .plain,
            target: self,
            action: #selector(cancelSelection)
        )
        self.title = "チームを選択"
    }

    @objc private func cancelSelection() {
        guard !self.didComplete else { return }
        self.didComplete = true
        self.completionHandler?(.failure(OperationError.cancelled))
    }
    
    #if !os(tvOS)
    override var preferredStatusBarStyle: UIStatusBarStyle {
        return .lightContent
    }
    #endif
    
    override func numberOfSections(in tableView: UITableView) -> Int {
        return 1
    }
    
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return teams?.count ?? 0
    }
    
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        // Guard double-taps: resuming the continuation twice crashes.
        guard !self.didComplete, let team = self.teams?[indexPath.row] else { return }
        self.didComplete = true
        tableView.isUserInteractionEnabled = false
        self.completionHandler?(.success(team))
    }
    
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "TeamCell", for: indexPath) as! InsetGroupTableViewCell

        cell.textLabel?.text = self.teams?[indexPath.row].name
        cell.detailTextLabel?.text = self.teams?[indexPath.row].type.localizedDescription
        if indexPath.row == 0
        {
            cell.style = InsetGroupTableViewCell.Style.top
        } else if indexPath.row == self.tableView(self.tableView, numberOfRowsInSection: indexPath.section) - 1 {
            cell.style = InsetGroupTableViewCell.Style.bottom
        } else {
            cell.style = InsetGroupTableViewCell.Style.middle
        }

        return cell
    }
    
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        "開発者チーム"
    }
    
}
